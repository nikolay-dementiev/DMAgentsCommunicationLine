import CommunicationLineService
import CommunicationLineWire
import Foundation
import Testing

/// How an `events` answer is cut to the frame, on a real service whose frame is made small by the
/// `service.frame_max` setting: a page never exceeds the frame, and one event larger than a frame
/// is refused with its position and the setting that raises the limit.
struct DispatcherEventsFrameTests {
  private struct World {
    let fixture: ServiceFixture
    let owner: String
    /// A second runtime on the same store, opened after the frame setting was lowered.
    let narrow: ServiceRuntime
    let frame: Int
    let sender: (id: String, token: String)
    let recipients: [String]
  }

  /// `agents` principals of one family whose names have the given length; the first one reads.
  private func makeWorld(frame: Int, agents: Int, nameLength: Int = 0) throws -> World {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    let padding = String(repeating: "n", count: nameLength)
    let family = nameLength == 0 ? "F" : padding
    var enrolled: [(id: String, token: String)] = []
    for number in 0..<agents {
      let name = nameLength == 0 ? "agent\(number)" : "n\(number)" + padding
      let role = nameLength == 0 ? "agent" : padding
      enrolled.append(try fixture.enrol(owner: owner, family: family, name: name, role: role))
    }
    let setting = fixture.call(
      "setting.set", token: owner,
      ["key": .string("service.frame_max"), "value": .integer(Int64(frame))])
    #expect(setting.failure == nil, "the frame setting is accepted")
    let narrow = try ServiceRuntime.open(storeFolder: fixture.folder, clock: fixture.clock)
    return World(
      fixture: fixture, owner: owner, narrow: narrow, frame: frame, sender: enrolled[0],
      recipients: enrolled.dropFirst().map(\.id))
  }

  private func send(_ world: World, body: String) -> WireResponse {
    world.fixture.call(
      "send", token: world.sender.token,
      [
        "to": .array(world.recipients.map { .string($0) }), "subject": .string("s"),
        "body": .string(body),
      ])
  }

  private func events(_ world: World, after: Int64) -> WireResponse {
    world.narrow.dispatcher.handle(
      WireRequest(
        token: world.sender.token, operation: "events", arguments: ["after": .integer(after)]))
  }

  private func positions(_ response: WireResponse) -> [Int64] {
    guard case .object(let fields)? = response.result, case .array(let items)? = fields["events"]
    else { return [] }
    return items.compactMap {
      guard case .object(let event) = $0, case .integer(let position)? = event["position"]
      else { return nil }
      return position
    }
  }

  private func through(_ response: WireResponse) -> Int64? {
    guard case .object(let fields)? = response.result, case .integer(let value)? = fields["through"]
    else { return nil }
    return value
  }

  @Test func test_events_withLongNamesAndManyRecipients_neverAnswersMoreThanTheFrame() throws {
    let world = try makeWorld(frame: 300_000, agents: 32, nameLength: 60)
    for _ in 0..<120 { #expect(send(world, body: ".").failure == nil, "the mail is sent") }

    var after: Int64 = 0
    var seen: [Int64] = []
    var pages = 0
    while seen.count < 120 {
      let response = events(world, after: after)
      #expect(response.failure == nil, "a page after \(after) is answered, not refused")
      let size = try WireCoding.encode(response).count
      #expect(size <= world.frame, "the encoded answer of \(size) bytes fits the frame")
      guard let next = through(response), next > after else {
        Issue.record("the reader cannot move on from \(after)")
        return
      }
      seen += positions(response)
      after = next
      pages += 1
    }

    #expect(seen == Array(1...120), "every event once and in order")
    #expect(pages > 1, "the history needed more than one page, so the cut was exercised")
  }

  @Test func test_events_oneEventLargerThanTheFrame_isRefusedWithItsPositionAndTheSetting() throws {
    let world = try makeWorld(frame: 4_096, agents: 2)
    #expect(send(world, body: "small").failure == nil, "a small mail first")
    #expect(send(world, body: String(repeating: "x", count: 8_000)).failure == nil, "a big one")

    let first = events(world, after: 0)
    let second = events(world, after: 1)

    #expect(positions(first) == [1], "the small event passes alone")
    #expect(through(first) == 1, "and the page ends before the one that does not fit")
    #expect(second.failure?.code == .frameTooLarge, "the big event is refused by its own code")
    #expect(
      second.failure?.message.contains("position 2") == true,
      "the message names the position: \(second.failure?.message ?? "")")
    #expect(
      second.failure?.message.contains("service.frame_max") == true,
      "and the setting to raise: \(second.failure?.message ?? "")")
  }

  @Test func test_events_theRefusalNamesTheEvent_notTheEndOfThePage() throws {
    let world = try makeWorld(frame: 4_096, agents: 2)
    #expect(send(world, body: String(repeating: "x", count: 8_000)).failure == nil, "a big one")
    let outsiderA = try world.fixture.enrol(owner: world.owner, family: "G", name: "ga")
    let outsiderB = try world.fixture.enrol(owner: world.owner, family: "G", name: "gb")
    let hidden = world.fixture.call(
      "send", token: outsiderA.token,
      [
        "to": .array([.string(outsiderB.id)]), "subject": .string("s"),
        "body": .string("not for the reader"),
      ])
    #expect(hidden.failure == nil, "a mail that the reader may not read follows the big one")

    let refused = events(world, after: 0)

    #expect(
      refused.failure?.message.contains("position 1") == true,
      "the event that does not fit, not the position where the page would end: \(refused.failure?.message ?? "")"
    )
  }

  @Test func test_events_aFirstEventThatDoesNotFit_leavesOnlytheRefusalInTheActivityLog() throws {
    let world = try makeWorld(frame: 4_096, agents: 2)
    #expect(send(world, body: String(repeating: "x", count: 8_000)).failure == nil, "a big one")

    let refused = world.narrow.dispatcher.handle(
      WireRequest(
        token: world.sender.token, operation: "events",
        arguments: ["after": .integer(0), "run": .string("r1"), "wait": .integer(1)]))
    let log = world.fixture.call("activity.list", token: world.owner, ["limit": .integer(50)])

    #expect(refused.failure?.code == .frameTooLarge, "the refusal")
    guard case .object(let fields)? = log.result, case .array(let records)? = fields["records"]
    else {
      Issue.record("the log is not a list: \(log)")
      return
    }
    let outcomes = records.compactMap { record -> String? in
      guard case .object(let row) = record, case .string("events")? = row["operation"],
        case .string(let outcome)? = row["outcome"]
      else { return nil }
      return outcome
    }
    #expect(outcomes == ["frame_too_large"], "one record, the refusal, and no ok before it")
    let who = world.narrow.dispatcher.handle(
      WireRequest(token: world.sender.token, operation: "whoami", arguments: [:]))
    #expect(
      try world.fixture.field(who, "listening_since_ms") == .null,
      "a run whose first page cannot be sent holds no place")
  }

  @Test func test_events_aBodyOfManyZeroBytes_isAnsweredWithTheDefaultFrame() throws {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    let alice = try fixture.enrol(owner: owner, family: "A", name: "alice")
    let bob = try fixture.enrol(owner: owner, family: "A", name: "bob")
    let body = String(repeating: "\u{0}", count: 262_144)
    let sent = fixture.call(
      "send", token: alice.token,
      ["to": .array([.string(bob.id)]), "subject": .string("s"), "body": .string(body)])
    #expect(sent.failure == nil, "the largest body is stored")

    let response = fixture.call("events", token: alice.token)

    #expect(response.failure == nil, "its escaped form still fits the default frame")
    #expect(positions(response) == [1], "and is shown")
  }
}
