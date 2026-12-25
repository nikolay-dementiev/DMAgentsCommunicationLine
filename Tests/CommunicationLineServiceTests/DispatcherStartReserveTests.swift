import CommunicationLineDomain
import CommunicationLineWire
import Foundation
import Testing

/// `start.reserve` through the service: the starter asks, the answer is a reservation or a reason.
struct DispatcherStartReserveTests {
  private struct World {
    let fixture: ServiceFixture
    let owner: String
    let starter: String
    let alpha: (id: String, token: String)
    let beta: (id: String, token: String)
  }

  /// The elapsed time of a service whose wall clock jumps and whose real time stands still.
  private struct Stopped: ElapsedTimeSource {
    func elapsed() -> TimeInterval { 0 }
  }

  private func makeWorld(elapsed: (any ElapsedTimeSource)? = nil) throws -> World {
    let fixture = try ServiceFixture(elapsed: elapsed)
    let owner = try fixture.bootstrapOwner()
    let alpha = try fixture.enrol(owner: owner, family: "A", name: "alpha")
    let beta = try fixture.enrol(owner: owner, family: "A", name: "beta")
    let starter = try fixture.string(fixture.call("starter.issue", token: owner), "token")
    _ = fixture.call(
      "start_rule.add", token: owner,
      ["agent": .string(alpha.id), "source_family": .string("A"), "kind": .string("wake")])
    _ = fixture.call(
      "presence.report", token: alpha.token,
      [
        "client": .string("c"), "coverage": .string("turn_end"), "session_id": .string("s"),
        "state": .string("open"), "turn": .string("idle"),
        "client_pid": .integer(Int64(getpid())),
      ])
    return World(fixture: fixture, owner: owner, starter: starter, alpha: alpha, beta: beta)
  }

  private func send(_ world: World) {
    _ = world.fixture.call(
      "send", token: world.beta.token,
      ["to": .array([.string(world.alpha.id)]), "subject": .string("s"), "body": .string("b")])
  }

  private func reserve(_ world: World) -> WireResponse {
    world.fixture.call(
      "start.reserve", token: world.starter,
      ["agent": .string(world.alpha.id), "kind": .string("wake"), "session_id": .string("s")])
  }

  @Test func test_anAdmittedStart_namesItsLettersWarmthAndPrice() throws {
    let world = try makeWorld()
    send(world)

    #expect(
      reserve(world).result
        == .object([
          "start": .integer(1), "letters": .integer(1), "warmth": .string("cold"),
          "reserved_cents": .integer(300),
        ]))
  }

  @Test func test_aRefusal_isAnAnswerWithAReasonAndARetry() throws {
    let world = try makeWorld()

    #expect(
      reserve(world).result
        == .object(["reason": .string("nothing_waits"), "retry_at_ms": .null]))
  }

  private func presence(_ world: World, turn: String) {
    _ = world.fixture.call(
      "presence.report", token: world.alpha.token,
      [
        "client": .string("c"), "coverage": .string("turn_end"), "session_id": .string("s"),
        "state": .string("open"), "turn": .string(turn), "client_pid": .integer(Int64(getpid())),
      ])
  }

  private func report(_ world: World, _ start: Int64, _ result: String) -> WireResponse {
    world.fixture.call(
      "start.report", token: world.starter,
      ["start": .integer(start), "result": .string(result)])
  }

  @Test func test_theReportsOfTheSession_endTheStartAndMakeTheNextOneWarm() throws {
    let world = try makeWorld()
    send(world)
    _ = reserve(world)
    #expect(report(world, 1, "posted").failure == nil, "posted is accepted")

    presence(world, turn: "busy")
    presence(world, turn: "idle")
    send(world)

    #expect(try world.fixture.string(reserve(world), "warmth") == "warm", "its turn just ended")
    #expect(report(world, 1, "not_posted").failure?.code == .badRequest, "it was posted")
  }

  @Test func test_aReportAboutNoStartOrWithAnUnknownResult_isRefused() throws {
    let world = try makeWorld()

    #expect(report(world, 7, "posted").failure?.code == .unknownStart, "no start 7")
    #expect(report(world, 7, "woke").failure?.code == .badRequest, "not a result")
    send(world)
    _ = reserve(world)
    _ = report(world, 1, "posted")
    #expect(report(world, 1, "not_posted").failure?.code == .badRequest, "it was posted")
  }

  @Test func test_anOpenStartWithoutAWord_isNamed_andPostedAfterNotPostedIsRefused() throws {
    let world = try makeWorld()
    send(world)
    _ = reserve(world)
    send(world)

    #expect(
      reserve(world).result
        == .object([
          "reason": .string("start_open"), "retry_at_ms": .null, "start": .integer(1),
        ]),
      "the id of the start in the way")

    _ = report(world, 1, "not_posted")
    #expect(report(world, 1, "posted").failure?.code == .startEnded, "the words contradict")
  }

  @Test func test_aWallClockThatJumpsForward_givesNoRoomBack() throws {
    let world = try makeWorld(elapsed: Stopped())
    send(world)
    _ = reserve(world)
    try RawFile(folder: world.fixture.folder).execute(
      "UPDATE starts SET ended_at_ms = reserved_at_ms, outcome = 'turn_ended'")
    send(world)

    world.fixture.clock.advance(days: 30)

    #expect(
      try world.fixture.string(reserve(world), "reason") == "agent_limit",
      "the month did not pass")
  }
}
