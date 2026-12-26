import CommunicationLineWire
import Foundation
import Testing

/// `start.list` through the service: the starts themselves, ids and counts and nothing about a
/// letter.
struct DispatcherStartListTests {
  private let fixture: ServiceFixture
  private let owner: String
  private let starter: String
  private let observer: String
  private let alpha: (id: String, token: String)
  private let beta: (id: String, token: String)
  private let sender: (id: String, token: String)

  init() throws {
    fixture = try ServiceFixture()
    owner = try fixture.bootstrapOwner()
    alpha = try fixture.enrol(owner: owner, family: "A", name: "alpha")
    beta = try fixture.enrol(owner: owner, family: "A", name: "beta")
    sender = try fixture.enrol(owner: owner, family: "A", name: "sender")
    starter = try fixture.string(fixture.call("starter.issue", token: owner), "token")
    observer = try fixture.string(fixture.call("observer.issue", token: owner), "token")
    for agent in [alpha, beta] {
      _ = fixture.call(
        "start_rule.add", token: owner,
        ["agent": .string(agent.id), "source_family": .string("A"), "kind": .string("wake")])
      _ = fixture.call(
        "presence.report", token: agent.token,
        [
          "client": .string("c"), "coverage": .string("turn_end"), "session_id": .string("s"),
          "state": .string("open"), "turn": .string("idle"),
          "client_pid": .integer(Int64(getpid())),
        ])
    }
  }

  private func send(to agent: (id: String, token: String)) {
    _ = fixture.call(
      "send", token: sender.token,
      ["to": .array([.string(agent.id)]), "subject": .string("s"), "body": .string("b")])
  }

  private func start(_ agent: (id: String, token: String)) throws -> Int64 {
    let answer = fixture.call(
      "start.reserve", token: starter,
      ["agent": .string(agent.id), "kind": .string("wake"), "session_id": .string("s")])
    guard case .integer(let start) = try fixture.field(answer, "start") else { return 0 }
    return start
  }

  private func report(_ start: Int64, _ result: String) {
    _ = fixture.call(
      "start.report", token: starter, ["start": .integer(start), "result": .string(result)])
  }

  private func list(
    _ arguments: [String: WireValue] = [:], token: String? = nil
  ) -> WireResponse {
    fixture.call("start.list", token: token ?? starter, arguments)
  }

  private func rows(_ arguments: [String: WireValue] = [:]) throws -> [[String: WireValue]] {
    guard case .array(let starts) = try fixture.field(list(arguments), "starts") else { return [] }
    return starts.compactMap {
      guard case .object(let fields) = $0 else { return nil }
      return fields
    }
  }

  private func ids(_ arguments: [String: WireValue] = [:]) throws -> [Int64] {
    try rows(arguments).compactMap {
      guard case .integer(let start)? = $0["start"] else { return nil }
      return start
    }
  }

  /// alpha: a posted start that is over (1), then one that was not posted (3); beta: an open one (2).
  private func threeStarts() throws {
    send(to: alpha)
    send(to: alpha)
    report(try start(alpha), "posted")
    for turn in ["busy", "idle"] {
      _ = fixture.call(
        "presence.report", token: alpha.token,
        [
          "client": .string("c"), "coverage": .string("turn_end"), "session_id": .string("s"),
          "state": .string("open"), "turn": .string(turn),
          "client_pid": .integer(Int64(getpid())),
        ])
    }
    send(to: beta)
    _ = try start(beta)
    send(to: alpha)
    report(try start(alpha), "not_posted")
  }

  @Test func test_aStart_isListedWithItsCountsAndTimes() throws {
    send(to: alpha)
    fixture.clock.advance(seconds: 10)
    send(to: alpha)
    _ = try start(alpha)

    let row = try #require(try rows().first)

    #expect(
      Set(row.keys) == [
        "start", "agent", "kind", "warmth", "reserved_cents", "used_cents", "letters",
        "reserved_at_ms", "posted_at_ms", "activity_at_ms", "ended_at_ms", "outcome", "left",
        "left_oldest_at_ms",
      ], "nothing else, so nothing about a letter")
    #expect(row["agent"] == .string(alpha.id), "whose")
    #expect(row["letters"] == .integer(2), "how many counted")
    #expect(row["left"] == .integer(2), "both still wait")
    #expect(row["left_oldest_at_ms"] == .integer(1_800_000_000_000), "since when the older one")
    #expect(row["outcome"] == .null, "open")
    #expect(try fixture.field(list(), "next") == .null, "one page")
  }

  @Test func test_theNewestComeFirst_andPagesGoOn() throws {
    try threeStarts()

    #expect(try ids() == [3, 2, 1], "newest first")
    #expect(try ids(["limit": .integer(2)]) == [3, 2], "a page")
    let next = try fixture.field(list(["limit": .integer(2)]), "next")
    #expect(next == .integer(2), "goes on after the last")
    #expect(try ids(["after": next]) == [1], "the rest")
  }

  @Test func test_theListIsNarrowedByAgentAndOpen() throws {
    try threeStarts()

    #expect(try ids(["agent": .string(alpha.id)]) == [3, 1], "of one agent")
    #expect(try ids(["open": .bool(true)]) == [2], "only the open one")
  }

  @Test func test_latest_givesTheNewestAndTheOneWithTheGreatestMark() throws {
    try threeStarts()

    #expect(try ids(["latest": .bool(true)]) == [3, 2, 1], "3 has no mark, so 1 comes too")
    #expect(
      try ids(["latest": .bool(true), "agent": .string(beta.id)]) == [2], "both in one row")
    #expect(
      list(["latest": .bool(true), "open": .bool(true)]).failure?.code == .badRequest,
      "they cannot be asked together")
  }

  @Test func test_left_isSaidOnlyForTheGreatestMark() throws {
    send(to: alpha)
    report(try start(alpha), "posted")
    for turn in ["busy", "idle"] {
      _ = fixture.call(
        "presence.report", token: alpha.token,
        [
          "client": .string("c"), "coverage": .string("turn_end"), "session_id": .string("s"),
          "state": .string("open"), "turn": .string(turn),
          "client_pid": .integer(Int64(getpid())),
        ])
    }
    send(to: alpha)
    _ = try start(alpha)
    send(to: alpha)

    #expect(try rows().map { $0["left"] } == [.integer(2), .null], "the letter above waits apart")
  }

  @Test func test_left_doesNotCountALetterThatCouldNeverStartTheAgent() throws {
    _ = fixture.call(
      "send", token: alpha.token,
      ["to": .array([.string(alpha.id)]), "subject": .string("own"), "body": .string("b")])
    send(to: alpha)
    _ = try start(alpha)

    #expect(try rows().map { $0["left"] } == [.integer(1)], "its own note starts nobody")
  }

  @Test func test_left_doesNotCountALetterFromASenderThatNoRuleCovers() throws {
    let outsider = try fixture.enrol(owner: owner, family: "B", name: "outsider")
    // It may write to the agent, and no start rule names it or its family.
    _ = fixture.call("rule.add", token: owner, ["from": .string("B"), "to": .string("A")])
    let sent = fixture.call(
      "send", token: outsider.token,
      ["to": .array([.string(alpha.id)]), "subject": .string("s"), "body": .string("b")])
    #expect(sent.failure == nil, "the letter arrives: \(String(describing: sent.failure))")
    send(to: alpha)
    _ = try start(alpha)

    #expect(try rows().map { $0["left"] } == [.integer(1)], "only the letter a rule covers")
  }

  @Test func test_theOwnerAndTheObserverMayList_andNoAgent() {
    #expect(list(token: owner).failure == nil, "the owner")
    #expect(list(token: observer).failure == nil, "the observer")
    #expect(list(token: alpha.token).failure?.code.errorClass == .permission, "no agent")
  }

  // MARK: - The stop

  private var stopFile: URL { fixture.folder.appendingPathComponent("autostart.stop") }

  @Test func test_whileTheStopFileIsThere_everyReservationIsRefusedFirst() throws {
    try Data().write(to: stopFile)
    let asked: [String: WireValue] = [
      "agent": .string(alpha.id), "kind": .string("wake"), "session_id": .string("other"),
    ]

    let stopped = fixture.call("start.reserve", token: starter, asked).result
    try FileManager.default.removeItem(at: stopFile)
    send(to: alpha)

    #expect(
      stopped == .object(["reason": .string("stopped"), "retry_at_ms": .null]),
      "before a wrong session or nothing waiting is noticed")
    #expect(try start(alpha) == 1, "and admitted again once the file is gone")
  }
}
