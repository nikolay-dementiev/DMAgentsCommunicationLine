import AgentMailWakeState
import Foundation
import Testing

struct WordingTests {
  private let wording = Wording(timeZone: TimeZone(identifier: "UTC") ?? .current)

  private func row(
    client: String? = nil, folder: String? = nil, open: Bool = false, busySince: Date? = nil
  ) -> AgentRow {
    AgentRow(
      key: "k", name: "worker", family: "fam", client: client, folder: folder, sessionOpen: open,
      busySince: busySince,
      observation: AgentObservation(pending: ["commline": 2], delivery: .nothing, paused: false))
  }

  @Test func test_anOpenSession_isToldWhatToAsk() {
    let text = wording.body(for: row(open: true))

    #expect(
      text == "2 unhandled. This session is not woken automatically. In it, ask: check mail", "open"
    )
  }

  @Test func test_noOpenSession_namesTheClientAndTheFolder() {
    let text = wording.body(for: row(client: "claude-code", folder: "my-project"))

    #expect(
      text == "2 unhandled. No open session. Open claude-code in my-project and ask: check mail",
      "closed")
  }

  @Test func test_noOpenSession_andNothingKnown_saysSo() {
    #expect(
      wording.body(for: row())
        == "2 unhandled. No open session. Start one for this agent and ask: check mail",
      "no client")
  }

  @Test func test_aTurnOlderThanTheLimit_saysWhatIsKnown() {
    let since = Date(timeIntervalSince1970: 1_800_000_000)
    let text = wording.body(for: row(open: true, busySince: since))

    #expect(text.contains("In one turn since 08:00"), "the time of the turn: \(text)")
    #expect(text.contains("not woken") == false, "it does not claim what it does not know")
  }

  @Test func test_everyInsertedName_goesThroughTheSafeText() {
    let hostile = row(client: "x\u{202E}y", folder: "-e`$(id)")
    let text = wording.body(for: hostile)

    #expect(
      text.contains("\u{202E}") == false && text.contains("`") == false,
      "no control or quote: \(text)")
    #expect(
      text.contains("-e?") && text.contains("$") == false,
      "the folder is cleaned, not dropped: \(text)")
  }

  @Test func test_aLongFolderAndClient_areEachCutAtTheNameLimit_beforeTheyAreInserted() {
    let text = wording.body(
      for: row(
        client: String(repeating: "c", count: 100), folder: String(repeating: "f", count: 100)))
    let cut = "…"

    #expect(
      text.contains(String(repeating: "f", count: 40) + cut + " and ask"), "the folder: \(text)")
    #expect(
      text.contains("Open " + String(repeating: "c", count: 40) + cut + " in "),
      "the client: \(text)")
  }

  @Test func test_theTitleCarriesTheNews_andTheBodyStartsWithTheCount() {
    let first = wording.title(for: row(), reminder: false)

    #expect(first.hasSuffix("has 2 unhandled mails"), "who and how many: \(first)")
    #expect(wording.title(for: row(), reminder: true).hasPrefix("Still waiting: "), "a reminder")
    #expect(wording.body(for: row()).hasPrefix("2 "), "a digit first")
  }
}
