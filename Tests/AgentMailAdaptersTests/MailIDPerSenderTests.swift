import AgentMailFileChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

/// Two senders may use one Mail-Id (the store allows it), so a Mail-Id alone never identifies a
/// message of this agent.
@Suite struct MailIDPerSenderTests {
  private struct Events: EventLog { func record(_ event: Event) {} }
  private struct Clock: WallClock { func nowMs() -> Int64 { 1 } }

  private let gamma = Peer(name: "gamma", role: "GAMMA", principalID: "pid-gamma", mode: .file)
  private let folder = TemporaryFolder()

  private func set() -> ChannelSet {
    ChannelSet(
      channels: [makeChannel(folder, role: "GAMMA")], peers: [alice, bob],
      outbox: JSONOutbox(directory: folder.file("o")),
      ledger: JSONLLedger(path: folder.file("l.jsonl"), lockPath: folder.file("l.lock")),
      events: Events(), clock: Clock(), timeout: .seconds(hangGuard), family: nil
    )
  }

  private func send(from role: String, _ id: String = idA) async throws -> DeliveryResult {
    try await makeChannel(folder, role: role).deliver(mail(id), to: gamma)
  }

  private func appendByHand(from role: String, _ id: String) {
    let entry = EntryFormatter.format(
      time: "2026-12-02 09:30", from: role, to: "GAMMA", tag: "INFO", subject: "Other",
      arrow: "->", mailID: id, route: "dual", body: "Body")
    let path = folder.file("box/MAILBOX.md")
    let before = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    folder.write("box/MAILBOX.md", before + "\n" + entry)
  }

  @Test func aHandledMessageOfOneSenderDoesNotHideAnotherSendersMessage() async throws {
    folder.write("box/MAILBOX.md", "")
    _ = try await send(from: "ALPHA")
    let mine = set()
    _ = try await mine.acknowledge(idA)

    appendByHand(from: "BETA", idA)
    let report = try await mine.inbox()

    #expect(report.items.map(\.primary.from) == ["bob"], "bob's message is shown: \(report.items)")
  }

  @Test func aSendIsNotTakenForAnotherSendersMessage() async throws {
    folder.write("box/MAILBOX.md", "")
    _ = try await send(from: "ALPHA")

    let second = try await send(from: "BETA")

    #expect(second == .delivered, "bob's copy is written, not reported as already there")
  }

  @Test func twoSendersWithOneMailIDAreTwoItems() async throws {
    folder.write("box/MAILBOX.md", "")
    _ = try await send(from: "ALPHA")
    appendByHand(from: "BETA", idA)

    let report = try await set().inbox()

    #expect(report.items.count == 2, "one item per sender: \(report.items)")
  }

  @Test func readAndAckNameTheSenderOfASharedMailID() async throws {
    folder.write("box/MAILBOX.md", "")
    _ = try await send(from: "ALPHA")
    _ = try await send(from: "BETA")
    let mine = set()

    let read = try await mine.read("\(idA)@bob")
    let acknowledged = try await mine.acknowledge("\(idA)@bob")

    #expect(read.item.shownKey == "\(idA)@bob", "the key that `ack` accepts is shown")
    #expect(acknowledged.shownKey == "\(idA)@bob", "and the handled message is named")
  }

  @Test func aSharedMailIDIsAcknowledgedOneSenderAtATime() async throws {
    folder.write("box/MAILBOX.md", "")
    _ = try await send(from: "ALPHA")
    _ = try await send(from: "BETA")
    let mine = set()

    await #expect(throws: ItemError.ambiguousKey(idA, ["\(idA)@alice", "\(idA)@bob"])) {
      _ = try await mine.acknowledge(idA)
    }
    _ = try await mine.acknowledge("\(idA)@bob")

    let report = try await mine.inbox()
    #expect(report.items.map(\.shownKey) == [idA], "one is left, so the Mail-Id names it again")
    #expect(report.items.map(\.primary.from) == ["alice"], "alice's message is still waiting")
  }

  @Test func aLedgerRecordWithoutASenderStillMatchesByMailID() async throws {
    folder.write("box/MAILBOX.md", "")
    folder.write("l.jsonl", "{\"at_ms\":1,\"key\":\"mid:\(idA)\",\"v\":1}\n")
    _ = try await send(from: "ALPHA")

    let report = try await set().inbox()

    #expect(report.items.isEmpty, "a record written by an earlier version stays handled")
  }

  @Test(arguments: [
    "## 2026-12-02 09:30 [ALPHA -> GAMMA: INFO] Quoted\n\nMail-Id: \(idA)\n",
    "## 2026-12-02 09:30 [ALPHA -> GAMMA: INFO] Not a UUID\nMail-Id: nothing\n\nBody\n",
  ])
  func aQuotedOrMalformedMailIDGivesTheEntryNoMailID(text: String) async throws {
    folder.write("box/MAILBOX.md", text)

    let report = try await set().inbox()

    #expect(report.items.map(\.key.isPositional) == [true], "keyed by position: \(report.items)")
  }
}
