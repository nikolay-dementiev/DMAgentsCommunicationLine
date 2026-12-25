import CommunicationLineWire
import Foundation
import Testing

/// The starter credential may call `whoami` and the `start.` operations of the starter, and
/// nothing else.
struct StarterAccessTests {
  private static let allowed: Set<String> = [
    "whoami", "start.waiting", "start.reserve", "start.report", "start.list",
  ]

  private struct World {
    let fixture: ServiceFixture
    let owner: String
    let observer: String
    let starter: String
    let alpha: (id: String, token: String)
  }

  private func makeWorld() throws -> World {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    let alpha = try fixture.enrol(owner: owner, family: "A", name: "alpha")
    let observer = try fixture.string(fixture.call("observer.issue", token: owner), "token")
    let starter = try fixture.string(fixture.call("starter.issue", token: owner), "token")
    return World(
      fixture: fixture, owner: owner, observer: observer, starter: starter, alpha: alpha)
  }

  /// Every operation the starter must not call, with arguments that would succeed for the right
  /// caller, so that a refusal can only come from who is asking.
  private func refused(_ world: World) -> [(String, [String: WireValue])] {
    let target = WireValue.string(world.alpha.id)
    let edge: [String: WireValue] = ["from": .string("A"), "to": .string("B")]
    let setting: [String: WireValue] = ["key": .string("health.threshold")]
    return [
      ("send", ["to": .array([target]), "subject": .string("s"), "body": .string("b")]),
      ("inbox", [:]), ("read", ["id": .string("m1")]), ("acknowledge", ["id": .string("m1")]),
      ("wait", ["timeout": .integer(1)]), ("events", [:]),
      (
        "presence.report",
        [
          "client": .string("c"), "coverage": .string("none"), "session_id": .string("s"),
          "state": .string("ended"), "turn": .string("idle"),
        ]
      ),
      ("owner.credential", [:]),
      (
        "principal.create",
        ["family": .string("A"), "role": .string("agent"), "name": .string("gamma")]
      ),
      ("principal.disable", ["principal": target]), ("principal.enable", ["principal": target]),
      ("principal.list", [:]), ("credential.issue", ["principal": target]),
      (
        "grant.add",
        ["reader_kind": .string("principal"), "reader": target, "target_kind": .string("global")]
      ),
      ("grant.revoke", ["id": .integer(1)]), ("grant.list", [:]), ("rule.add", edge),
      ("rule.remove", edge), ("rule.list", [:]), ("setting.get", setting),
      ("setting.set", ["key": .string("health.threshold"), "value": .integer(5)]),
      ("setting.list", [:]), ("setting.audit", [:]), ("activity.list", [:]), ("health", [:]),
      ("health.cleanup", [:]), ("observer.issue", [:]), ("observer.revoke", [:]),
      ("starter.issue", [:]), ("starter.revoke", [:]),
      (
        "start_rule.add",
        ["agent": target, "source_family": .string("A"), "kind": .string("wake")]
      ),
      ("start_rule.remove", ["id": .integer(1)]), ("start_rule.list", [:]),
    ]
  }

  private func operations(of token: String, _ world: World) -> [String] {
    let answer = world.fixture.call("whoami", token: token)
    guard case .object(let fields)? = answer.result, case .object(let rights)? = fields["rights"],
      case .array(let names)? = rights["operations"]
    else {
      Issue.record("whoami lists operations: \(String(describing: answer))")
      return []
    }
    return names.compactMap { name in
      guard case .string(let text) = name else { return nil }
      return text
    }
  }

  /// An operation added later is in the list of some caller, and then missing from the table.
  @Test func test_theTableNamesEveryOperationOfTheService() throws {
    let world = try makeWorld()

    let known = Set(
      [world.owner, world.observer, world.starter, world.alpha.token].flatMap {
        operations(of: $0, world)
      })

    #expect(
      known.subtracting(Self.allowed).subtracting(refused(world).map(\.0)) == [],
      "every operation is allowed to the starter or tried below")
  }

  @Test func test_theStarter_isRefusedEveryOtherOperation_withThePermissionOutcome() throws {
    let world = try makeWorld()

    for (operation, arguments) in refused(world) {
      let response = world.fixture.call(operation, token: world.starter, arguments)

      #expect(
        response.failure?.code.errorClass == .permission,
        "\(operation) is refused with the permission outcome: \(String(describing: response))")
    }
  }

  @Test func test_whoami_saysStarter_andListsWhatItMayCall() throws {
    let world = try makeWorld()

    let kind = try world.fixture.string(
      world.fixture.call("whoami", token: world.starter), "kind")

    #expect(kind == "starter", "its kind")
    #expect(
      Set(operations(of: world.starter, world)).isSubset(of: Self.allowed),
      "and nothing outside what it may call")
  }

  @Test func test_aRefusalOfTheStarter_isRecordedAsTheStarters() throws {
    let world = try makeWorld()
    _ = world.fixture.call("health", token: world.starter)

    let log = world.fixture.call("activity.list", token: world.owner)

    guard case .object(let fields)? = log.result, case .array(let entries)? = fields["records"]
    else {
      Issue.record("the activity log has entries: \(String(describing: log.result))")
      return
    }
    let refusals = entries.filter { entry in
      guard case .object(let record) = entry else { return false }
      return record["actor"] == .string("starter") && record["operation"] == .string("health")
    }
    #expect(refusals.count == 1, "under its own actor")
  }

  @Test func test_aRevokedStarterToken_isRefused_andANewOneReplacesTheOld() throws {
    let world = try makeWorld()

    let second = try world.fixture.string(
      world.fixture.call("starter.issue", token: world.owner), "token")
    let old = world.fixture.call("whoami", token: world.starter)
    let new = world.fixture.call("whoami", token: second)
    _ = world.fixture.call("starter.revoke", token: world.owner)
    let afterwards = world.fixture.call("whoami", token: second)

    #expect(old.failure?.code.errorClass == .authentication, "the old token stopped")
    #expect(new.isSuccess, "the new one works")
    #expect(afterwards.failure?.code.errorClass == .authentication, "until it is revoked")
  }
}
