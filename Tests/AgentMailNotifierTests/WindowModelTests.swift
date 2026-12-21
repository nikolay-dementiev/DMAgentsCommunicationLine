import AgentMailNotifier
import AgentMailNotifierExchange
import Foundation
import Testing

private let utc = TimeZone(identifier: "UTC") ?? .current

struct WindowModelTests {
  @Test func test_oneRowPerAgent_withCountsAndTimes() {
    let model = WindowModel(
      snapshot: WaitingSnapshot(
        asOfMs: 51_600_000,
        agents: [
          WaitingAgent(name: "ann", family: "shop", count: 3, sinceMs: 50_700_000),
          WaitingAgent(name: "bob", family: "shop", count: 1, sinceMs: 0),
        ]), timeZone: utc)

    #expect(model.rows.map(\.name) == ["ann", "bob"], "in the order given")
    #expect(model.rows.first?.family == "family shop", "the family")
    #expect(model.rows.map(\.count) == ["3 mails", "1 mail"], "the counts")
    #expect(model.rows.first?.since == "since 14:05", "since when")
    #expect(model.asOf == "as of 14:20", "how old the picture is")
    #expect(model.advice == "Ask each session: check mail", "what to do")
    #expect(model.rows.first?.spoken == "ann, family shop, 3 mails, since 14:05", "read aloud")
  }

  @Test func test_withNothingWaiting_itSaysSo() {
    for snapshot in [nil, WaitingSnapshot(asOfMs: 0, agents: [])] {
      let model = WindowModel(snapshot: snapshot, timeZone: utc)

      #expect(model.rows.isEmpty, "no rows")
      #expect(model.empty == "No mail is waiting.", "said in words")
      #expect(model.advice.isEmpty, "nothing to ask")
    }
  }

  @Test func test_namesFromTheFileAreCleaned_andTheRowsAreCapped() {
    let agents = (0..<80).map {
      WaitingAgent(name: "a\u{202E}\($0)", family: "f\u{7}", count: 1, sinceMs: 0)
    }

    let model = WindowModel(
      snapshot: WaitingSnapshot(asOfMs: 0, agents: agents), timeZone: utc)

    #expect(model.rows.count == WindowModel.rowLimit, "capped")
    #expect(model.rows.first?.name == "a?0", "no direction characters")
    #expect(model.rows.first?.family == "family f?", "no control characters")
  }
}
