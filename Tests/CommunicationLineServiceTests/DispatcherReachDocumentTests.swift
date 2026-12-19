import CommunicationLineApplication
import CommunicationLineWire
import Foundation
import Testing

private final class SwitchableProcesses: ProcessInspecting, @unchecked Sendable {
  private let lock = NSLock()
  private var runs = true

  func stop() { lock.withLock { runs = false } }

  func process(of id: Int32) throws -> RunningProcess? {
    lock.withLock { runs ? RunningProcess(startMilliseconds: 7, userID: geteuid()) : nil }
  }
}

/// `principal.list` and `health` say how new mail reaches each agent, and only the owner sees the
/// id of a client session.
struct DispatcherReachDocumentTests {
  private let processes = SwitchableProcesses()
  private let fixture: ServiceFixture
  private let owner: String
  private let observer: String
  private let alice: (id: String, token: String)
  private let bob: (id: String, token: String)

  init() throws {
    fixture = try ServiceFixture(processes: processes)
    owner = try fixture.bootstrapOwner()
    observer = try fixture.string(fixture.call("observer.issue", token: owner), "token")
    alice = try fixture.enrol(owner: owner, family: "A", name: "alice")
    bob = try fixture.enrol(owner: owner, family: "A", name: "bob")
    let reported = fixture.call(
      "presence.report", token: alice.token,
      [
        "client": .string("some-client"), "coverage": .string("turn_end"),
        "session_id": .string("secret-session"), "state": .string("open"),
        "turn": .string("busy"), "client_pid": .integer(4321),
      ])
    #expect(reported.isSuccess, "reported")
    _ = fixture.call(
      "send", token: alice.token,
      ["to": .array([.string(bob.id)]), "subject": .string("s"), "body": .string("b")])
  }

  private func entry(_ name: String, of response: WireResponse) throws -> [String: WireValue] {
    for case .object(let fields) in try items(response) where fields["name"] == .string(name) {
      return fields
    }
    throw FixtureError.missing(name, response)
  }

  private func items(_ response: WireResponse) throws -> [WireValue] {
    guard case .array(let items) = try fixture.field(response, "principals") else {
      throw FixtureError.missing("principals", response)
    }
    return items
  }

  private func session(_ id: WireValue, state: String) -> WireValue {
    .object([
      "client": .string("some-client"), "session_id": id, "state": .string(state),
      "turn": .string("busy"),
      "reported_at_ms": .integer(1_800_000_000_000),
    ])
  }

  @Test(arguments: ["principal.list", "health"])
  func test_theOwner_seesReachAndTheSession(_ operation: String) throws {
    let response = fixture.call(operation, token: owner)

    let alice = try entry("alice", of: response)
    let bob = try entry("bob", of: response)
    #expect(alice["reach"] == .string("turn_end"), "mid-turn with a stop hook")
    #expect(alice["session"] == session(.string("secret-session"), state: "open"), "all of it")
    #expect(alice["watched_since_ms"] == nil, "no watch is reported any more")
    #expect(bob["reach"] == .string("none"), "nothing reported")
    #expect(bob["session"] == .null, "no session")
  }

  @Test(arguments: ["principal.list", "health"])
  func test_theObserver_doesNotSeeTheSessionID(_ operation: String) throws {
    let response = fixture.call(operation, token: observer)

    #expect(try entry("alice", of: response)["session"] == session(.null, state: "open"))
    #expect(!"\(response)".contains("secret-session"), "nowhere in the document")
  }

  @Test func test_aSessionWhoseProcessIsGone_readsAsEnded_andStaysAsStored() throws {
    processes.stop()

    let alice = try entry("alice", of: fixture.call("principal.list", token: owner))

    #expect(alice["reach"] == .string("none"))
    #expect(alice["session"] == session(.string("secret-session"), state: "ended"))
    #expect(try RawFile(folder: fixture.folder).text("SELECT state FROM presence") == "open")
  }

  @Test func test_health_countsThePendingThatNothingReaches_whateverTheSessionReports() throws {
    let before = fixture.call("health", token: owner)
    _ = fixture.call(
      "presence.report", token: bob.token,
      [
        "client": .string("c"), "coverage": .string("none"), "session_id": .string("s"),
        "state": .string("ended"), "turn": .string("idle"),
      ])
    let after = fixture.call("health", token: owner)

    #expect(try fixture.field(before, "not_reachable_with_pending") == .integer(1), "bob")
    #expect(
      try fixture.field(after, "not_reachable_with_pending") == .integer(1),
      "bob: a report cannot make him reachable")
  }
}
