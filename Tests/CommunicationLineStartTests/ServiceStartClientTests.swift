import CommunicationLineDomain
import CommunicationLineStart
import CommunicationLineWire
import Foundation
import Testing

/// What the runner makes of the answers of the service.
struct ServiceStartClientTests {
  private final class Script: ServiceConnection {
    var requests: [WireRequest] = []
    var answers: [WireResponse]
    var fails: ServiceConnectionError?
    var deadlines: [Date] = []

    init(_ answers: [WireValue]) { self.answers = answers.map { .success($0) } }

    func exchange(_ request: WireRequest) throws -> WireResponse {
      requests.append(request)
      if let fails { throw fails }
      return answers.count > 1 ? answers.removeFirst() : answers[0]
    }

    func exchange(_ request: WireRequest, deadline: Date) throws -> WireResponse {
      deadlines.append(deadline)
      return try exchange(request)
    }
  }

  private func client(_ script: Script) -> ServiceStartClient {
    ServiceStartClient(connection: script, token: "t")
  }

  private static func waiting(_ agent: String, next: WireValue) -> WireValue {
    .object([
      "agents": .array([
        .object([
          "principal": .string(agent), "kinds": .array([.string("wake")]), "count": .integer(2),
          "oldest_at_ms": .integer(1_000),
        ])
      ]), "next": next,
    ])
  }

  @Test func test_everyCall_hasAnEnd() throws {
    let script = Script([Self.waiting("a", next: .null)])

    _ = try client(script).pending()

    let deadline = try #require(script.deadlines.first, "a hung service does not hold the runner")
    #expect(deadline.timeIntervalSinceNow <= 30, "and it is near")
  }

  @Test func test_theEndOfACall_canBeHandedIn() throws {
    let script = Script([Self.waiting("a", next: .null)])

    _ = try ServiceStartClient(connection: script, token: "t", patience: 600).pending()

    let deadline = try #require(script.deadlines.first, "a deadline")
    #expect(deadline.timeIntervalSinceNow > 500, "for a loaded machine")
  }

  @Test func test_pending_readsEveryPage() throws {
    let script = Script([
      Self.waiting("a", next: .string("1000:a")), Self.waiting("b", next: .null),
    ])

    let agents = try client(script).pending()

    #expect(agents.map(\.agent.rawValue) == ["a", "b"], "both pages")
    #expect(agents.first?.oldestAt == Date(timeIntervalSince1970: 1), "milliseconds")
    #expect(script.requests.last?.arguments["after"] == .string("1000:a"), "goes on")
    #expect(script.requests.allSatisfy { $0.token == "t" }, "its token")
  }

  @Test func test_aCursorThatComesAgain_endsTheLook() {
    let script = Script([Self.waiting("a", next: .string("1000:a"))])

    #expect(throws: StartServiceError.unreadable) { try self.client(script).pending() }
  }

  @Test func test_latestStarts_asksForTheLatest_andReadsTheRow() throws {
    let script = Script([
      .object([
        "starts": .array([
          .object([
            "start": .integer(3), "agent": .string("a"), "reserved_at_ms": .integer(2_000),
            "posted_at_ms": .integer(3_000), "activity_at_ms": .null, "ended_at_ms": .null,
            "outcome": .null, "left": .integer(1), "left_oldest_at_ms": .integer(1_000),
          ])
        ]), "next": .null,
      ])
    ])

    let starts = try client(script).latestStarts()

    #expect(script.requests.first?.arguments == ["latest": .bool(true)], "no other filter")
    #expect(
      starts == [
        PastStartSummary(
          id: 3, agent: PrincipalID("a"), reservedAt: Date(timeIntervalSince1970: 2),
          postedAt: Date(timeIntervalSince1970: 3), left: 1,
          leftOldestAt: Date(timeIntervalSince1970: 1))
      ], "every field")
  }

  @Test func test_reserve_readsTheStart_orTheRefusal() throws {
    let admitted = Script([.object(["start": .integer(5), "letters": .integer(1)])])
    let refused = Script([
      .object(["reason": .string("start_open"), "retry_at_ms": .null, "start": .integer(2)])
    ])
    let limited = Script([
      .object(["reason": .string("budget"), "retry_at_ms": .integer(9_000)])
    ])

    #expect(
      try client(admitted).reserve(agent: PrincipalID("a"), kind: .wake, sessionID: "s")
        == .admitted(start: 5), "admitted")
    #expect(
      try client(refused).reserve(agent: PrincipalID("a"), kind: .wake, sessionID: "s")
        == .refused(reason: "start_open", retryAt: nil), "a start beside a reason is not ours")
    #expect(
      try client(limited).reserve(agent: PrincipalID("a"), kind: .wake, sessionID: "s")
        == .refused(reason: "budget", retryAt: Date(timeIntervalSince1970: 9)), "when again")
  }

  @Test func test_aServiceThatCannotBeReached_orSaysNo_isSaidSo() {
    let silent = Script([.object([:])])
    silent.fails = .unreachable("refused")
    let refusing = Script([.object([:])])
    refusing.answers = [.failure(code: .badRequest, message: "no")]

    #expect(throws: StartServiceError.unreachable) {
      try self.client(silent).report(start: 1, posted: true)
    }
    #expect(throws: StartServiceError.refused("bad_request")) {
      try self.client(refusing).report(start: 1, posted: false)
    }
    #expect(refusing.requests.first?.arguments["result"] == .string("not_posted"), "the word")
  }
}
