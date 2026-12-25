import CommunicationLineWire
import Foundation
import Testing

/// The owner's rules of who may be started by whose letters.
struct DispatcherStartRuleTests {
  private struct World {
    let fixture: ServiceFixture
    let owner: String
    let alpha: (id: String, token: String)
    let beta: (id: String, token: String)

    func add(_ arguments: [String: WireValue], token: String? = nil) -> WireResponse {
      var all: [String: WireValue] = ["agent": .string(alpha.id), "kind": .string("wake")]
      all.merge(arguments) { _, new in new }
      return fixture.call("start_rule.add", token: token ?? owner, all)
    }

    func listed(_ arguments: [String: WireValue] = [:]) -> [[String: WireValue]] {
      let answer = fixture.call("start_rule.list", token: owner, arguments)
      guard case .object(let fields)? = answer.result, case .array(let rules)? = fields["rules"]
      else {
        Issue.record("start_rule.list answers rules: \(String(describing: answer))")
        return []
      }
      return rules.compactMap {
        if case .object(let rule) = $0 { return rule }
        return nil
      }
    }
  }

  private func makeWorld() throws -> World {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    let alpha = try fixture.enrol(owner: owner, family: "A", name: "alpha")
    let beta = try fixture.enrol(owner: owner, family: "B", name: "beta")
    return World(fixture: fixture, owner: owner, alpha: alpha, beta: beta)
  }

  @Test func test_aRule_isAddedListedAndRemoved() throws {
    let world = try makeWorld()

    let added = world.add(["source_principal": .string(world.beta.id)])
    let id = try #require(
      world.listed().first?["id"], "the rule is listed: \(String(describing: added))")

    #expect(added.result == .object(["id": id]), "the answer is the id of the rule")
    let rule = try #require(world.listed().first, "one rule")
    #expect(rule["agent"] == .string(world.alpha.id), "who may be started")
    #expect(rule["source_kind"] == .string("principal"), "what kind of source")
    #expect(rule["source"] == .string(world.beta.id), "whose letters")
    #expect(rule["kind"] == .string("wake"), "the kind of start")
    #expect(rule["revoked_at_ms"] == .null, "it is live")
    let removed = world.fixture.call("start_rule.remove", token: world.owner, ["id": id])
    #expect(removed.isSuccess, "removed: \(String(describing: removed))")
    #expect(world.listed().first?["revoked_at_ms"] != .null, "the row stays, revoked")
  }

  @Test func test_theListOfOneAgent_holdsOnlyItsRules() throws {
    let world = try makeWorld()
    _ = world.add(["source_family": .string("B")])

    #expect(world.listed(["agent": .string(world.alpha.id)]).count == 1, "alpha has one")
    #expect(world.listed(["agent": .string(world.beta.id)]).isEmpty, "beta has none")
  }

  @Test(arguments: [
    ("kind", "resume", "unsupported_start_kind"),
    ("agent", "nobody", "unknown_principal"),
    ("source_principal", "nobody", "unknown_principal"),
    ("source_family", "nowhere", "unknown_family"),
  ])
  func test_aRuleThatNamesSomethingThatIsNot_isRefused(
    key: String, value: String, code: String
  ) throws {
    let world = try makeWorld()
    var arguments: [String: WireValue] = [key: .string(value)]
    if !key.hasPrefix("source") { arguments["source_family"] = .string("B") }

    let response = world.add(arguments)

    #expect(response.failure?.code.rawValue == code, "\(String(describing: response))")
    #expect(world.listed().isEmpty, "nothing is stored")
  }

  @Test func test_anAgentAsItsOwnSource_isRefused() throws {
    let world = try makeWorld()

    let response = world.add(["source_principal": .string(world.alpha.id)])

    #expect(response.failure?.code.rawValue == "invalid_rule", "\(String(describing: response))")
    #expect(world.listed().isEmpty, "nothing is stored")
  }

  @Test func test_aRule_needsExactlyOneSource() throws {
    let world = try makeWorld()

    let none = world.add([:])
    let both = world.add(
      ["source_principal": .string(world.beta.id), "source_family": .string("B")])

    #expect(none.failure?.code.rawValue == "bad_request", "no source")
    #expect(both.failure?.code.rawValue == "bad_request", "two sources")
  }

  @Test(arguments: [true, false])
  func test_aRuleThatNamesADisabledPrincipal_isRefused(disablesTheAgent: Bool) throws {
    let world = try makeWorld()
    let disabled = disablesTheAgent ? world.alpha.id : world.beta.id
    let off = world.fixture.call(
      "principal.disable", token: world.owner, ["principal": .string(disabled)])

    let response = world.add(["source_principal": .string(world.beta.id)])

    #expect(off.isSuccess, "disabled: \(off)")
    #expect(response.failure?.code.rawValue == "principal_disabled", "\(response)")
    #expect(world.listed().isEmpty, "no rule waits for the principal to be enabled again")
  }

  @Test func test_theActivityLog_namesWhatARuleTouched() throws {
    let world = try makeWorld()
    let added = world.add(["source_family": .string("B")])
    let id = try world.fixture.field(added, "id")
    _ = world.fixture.call("start_rule.remove", token: world.owner, ["id": id])

    let log = world.fixture.call("activity.list", token: world.owner, ["limit": .integer(50)])

    guard case .array(let records) = try world.fixture.field(log, "records"),
      case .integer(let n) = id
    else {
      Issue.record("the log is a list: \(log)")
      return
    }
    let targets = records.compactMap { record -> [WireValue]? in
      guard case .object(let row) = record, case .string(let operation)? = row["operation"],
        operation.hasPrefix("start_rule."), case .array(let targets)? = row["targets"]
      else { return nil }
      return targets
    }
    #expect(
      targets.prefix(2) == [
        [.string(String(n)), .string(world.alpha.id), .string("B")], [.string(String(n))],
      ], "the rule, the agent and the source; then the rule: \(targets)")
  }

  @Test func test_removingAnUnknownRule_isRefused() throws {
    let world = try makeWorld()

    let response = world.fixture.call("start_rule.remove", token: world.owner, ["id": .integer(9)])

    #expect(
      response.failure?.code.rawValue == "unknown_start_rule", "\(String(describing: response))")
  }

  @Test func test_anAgent_canNeitherAddNorListRules() throws {
    let world = try makeWorld()

    let add = world.add(["source_family": .string("B")], token: world.alpha.token)
    let list = world.fixture.call("start_rule.list", token: world.alpha.token)

    #expect(add.failure?.code.rawValue == "owner_required", "add: \(String(describing: add))")
    #expect(list.failure?.code.rawValue == "owner_required", "list: \(String(describing: list))")
  }

  @Test func test_aSendRuleAndAReadGrant_giveNoRightToStart() throws {
    let world = try makeWorld()

    let rule = world.fixture.call(
      "rule.add", token: world.owner, ["from": .string("B"), "to": .string("A")])
    let grant = world.fixture.call(
      "grant.add", token: world.owner,
      [
        "reader_kind": .string("principal"), "reader": .string(world.alpha.id),
        "target_kind": .string("global"),
      ])

    #expect(rule.isSuccess && grant.isSuccess, "both are given")
    #expect(world.listed().isEmpty, "no right to start comes with them")
  }
}
