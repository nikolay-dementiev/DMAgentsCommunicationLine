import CommunicationLineService
import CommunicationLineWire
import Foundation
import Testing

/// The `events` operation on a real service: who may call it, what a page holds, how a run is
/// counted and recorded.
struct DispatcherEventsTests {
  private struct World {
    let fixture: ServiceFixture
    let owner: String
    let observer: String
    let alice: (id: String, token: String)
    let bob: (id: String, token: String)
  }

  private func makeWorld() throws -> World {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    return World(
      fixture: fixture, owner: owner,
      observer: try fixture.string(fixture.call("observer.issue", token: owner), "token"),
      alice: try fixture.enrol(owner: owner, family: "A", name: "alice"),
      bob: try fixture.enrol(owner: owner, family: "A", name: "bob"))
  }

  private func send(_ world: World, subject: String = "s") throws -> String {
    try world.fixture.string(
      world.fixture.call(
        "send", token: world.alice.token,
        ["to": .array([.string(world.bob.id)]), "subject": .string(subject), "body": .string("b")]),
      "id")
  }

  private func events(
    _ world: World, token: String? = nil, _ arguments: [String: WireValue] = [:]
  ) -> WireResponse {
    world.fixture.call("events", token: token ?? world.alice.token, arguments)
  }

  private func lines(_ world: World, _ response: WireResponse) throws -> [[String: WireValue]] {
    guard case .array(let items) = try world.fixture.field(response, "events") else { return [] }
    return items.compactMap { if case .object(let fields) = $0 { fields } else { nil } }
  }

  private func integer(_ response: WireResponse, _ key: String, _ world: World) throws -> Int64? {
    guard case .integer(let value) = try world.fixture.field(response, key) else { return nil }
    return value
  }

  private func eventRecords(_ world: World) throws -> Int {
    let page = world.fixture.call("activity.list", token: world.owner, ["limit": .integer(50)])
    guard case .array(let items) = try world.fixture.field(page, "records") else { return -1 }
    return items.filter {
      guard case .object(let fields) = $0, case .string(let operation)? = fields["operation"]
      else { return false }
      return operation == "events"
    }.count
  }

  @Test func test_events_isForAnAgentOnly() throws {
    let world = try makeWorld()

    let owner = events(world, token: world.owner)
    let observer = events(world, token: world.observer)
    let anonymous = world.fixture.call("events")

    #expect(owner.failure?.code == .agentRequired, "the owner does not read mail")
    #expect(observer.failure?.code == .agentRequired, "the observer must not read mail")
    #expect(anonymous.failure?.code == .tokenRequired, "a token is needed")
  }

  @Test func test_events_showsAMessageAndItsAcknowledgementWithNames() throws {
    let world = try makeWorld()
    let id = try send(world, subject: "[TAG] hello")
    _ = world.fixture.call("acknowledge", token: world.bob.token, ["id": .string(id)])

    let response = events(world)

    let found = try lines(world, response)
    #expect(found.map { $0["type"] } == [.string("message"), .string("acknowledged")], "in order")
    #expect(found.map { $0["position"] } == [.integer(1), .integer(2)], "with their positions")
    guard case .object(let message)? = found.first?["message"] else {
      Issue.record("a message line carries the message")
      return
    }
    #expect(message["id"] == .string(id), "the message of read")
    #expect(message["subject"] == .string("[TAG] hello"), "with its subject")
    #expect(message["version"] == nil, "without the version of read")
    guard case .object(let names)? = found.first?["names"] else {
      Issue.record("a line names its principals")
      return
    }
    #expect(Set(names.keys) == [world.alice.id, world.bob.id], "the sender and the recipient")
    #expect(found.last?["recipient"] == .string(world.bob.id), "the acknowledgement names who")
    #expect(try integer(response, "through", world) == 2, "the page ends at the last event")
    #expect(try integer(response, "head", world) == 2, "and says where the head is")
  }

  @Test func test_events_afterAPosition_showsOnlyWhatFollows() throws {
    let world = try makeWorld()
    _ = try send(world)
    _ = try send(world)

    let response = events(world, ["after": .integer(1)])

    #expect(try lines(world, response).map { $0["position"] } == [.integer(2)], "above 1 only")
  }

  @Test func test_events_afterAPositionAboveTheHead_isRefused() throws {
    let world = try makeWorld()
    _ = try send(world)

    let response = events(world, ["after": .integer(9)])

    #expect(response.failure?.code == .positionUnknown, "the store never gave position 9")
  }

  @Test(arguments: [
    ["after": WireValue.integer(-1)], ["wait": .integer(-1)], ["after": .string("x")],
    ["end": .string("yes")], ["wait": .integer(1)], ["end": .bool(true)],
  ])
  func test_events_refusesArgumentsThatAreNotUsable(arguments: [String: WireValue]) throws {
    let world = try makeWorld()

    let response = events(world, arguments)

    #expect(response.failure?.code == .badRequest, "\(arguments) is a bad request")
  }

  @Test func test_events_withoutWaiting_leavesNoActivityRecord_andFailuresStillDo() throws {
    let world = try makeWorld()
    _ = try send(world)

    _ = events(world)
    let beforeFailure = try eventRecords(world)
    _ = events(world, ["after": .integer(99)])

    #expect(beforeFailure == 0, "a page of a run that does not follow is not recorded")
    #expect(try eventRecords(world) == 1, "a refused request is recorded as before")
  }

  @Test func test_aRunThatFollows_leavesOneRecord_howeverManyRequestsItMakes() throws {
    let world = try makeWorld()
    let run: [String: WireValue] = ["run": .string("r1"), "wait": .integer(1)]

    let first = events(world, run)
    let second = events(world, run)
    let third = events(world, ["run": .string("r2"), "wait": .integer(1)])

    #expect(first.isSuccess && second.isSuccess && third.isSuccess, "all three answered")
    #expect(try eventRecords(world) == 2, "one record for each run, none for each request")
  }

  @Test func test_aRunNamedOnItsFirstRequest_isRecordedOnce() throws {
    let world = try makeWorld()

    let first = events(world, ["run": .string("r1")])
    let next = events(world, ["run": .string("r1"), "wait": .integer(1)])

    #expect(first.isSuccess && next.isSuccess, "both answered")
    #expect(try eventRecords(world) == 1, "one record, from the request that took the place")
  }

  @Test func test_aThirdRunOfOnePrincipal_isRefused_andEndGivesThePlaceBack() throws {
    let world = try makeWorld()
    for run in ["r1", "r2"] {
      _ = events(world, ["run": .string(run), "wait": .integer(1)])
    }

    let refused = events(world, ["run": .string("r3"), "wait": .integer(1)])
    _ = events(world, ["run": .string("r1"), "end": .bool(true)])
    let admitted = events(world, ["run": .string("r3"), "wait": .integer(1)])

    #expect(refused.failure?.code == .tooManyFollowers, "the limit is two for one principal")
    #expect(admitted.isSuccess, "an ended run gave its place back")
  }

  @Test func test_aRunThatFollows_isListening_untilItsLeaseEnds() throws {
    let world = try makeWorld()
    let before = try world.fixture.field(
      world.fixture.call("whoami", token: world.alice.token), "listening_since_ms")
    _ = events(world, ["run": .string("r1"), "wait": .integer(1)])

    let during = try world.fixture.field(
      world.fixture.call("whoami", token: world.alice.token), "listening_since_ms")
    world.fixture.clock.advance(seconds: 61)
    let after = try world.fixture.field(
      world.fixture.call("whoami", token: world.alice.token), "listening_since_ms")

    #expect(before == .null, "nobody listens before the run")
    #expect(during == .integer(1_800_000_000_000), "the run listens since it began")
    #expect(after == .null, "and stops a lease time after its last request")
  }
}
