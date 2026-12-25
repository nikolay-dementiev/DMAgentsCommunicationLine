import CommunicationLineWire
import Foundation
import Testing

/// `whoami` answers a token about itself, in one shape for every kind of caller.
@Suite(.timeLimit(.minutes(10))) struct DispatcherWhoAmITests {
  private struct World {
    let fixture: ServiceFixture
    let owner: String
    let observer: String
    let alpha: (id: String, token: String)
    let head: (id: String, token: String)
    let beta: (id: String, token: String)
  }

  private func makeWorld() throws -> World {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    let alpha = try fixture.enrol(owner: owner, family: "A", name: "alpha")
    let head = try fixture.enrol(owner: owner, family: "A", name: "alpha head", role: "head")
    let beta = try fixture.enrol(owner: owner, family: "B", name: "beta")
    let observer = try fixture.string(fixture.call("observer.issue", token: owner), "token")
    return World(
      fixture: fixture, owner: owner, observer: observer, alpha: alpha, head: head, beta: beta)
  }

  private static let principalOperations = [
    "acknowledge", "events", "inbox", "presence.report", "read", "send", "setting.get",
    "setting.list",
    "wait",
    "whoami",
  ]
  private static let observerOperations = ["health", "principal.list", "start.list", "whoami"]
  private static let ownerOperations = [
    "activity.list", "credential.issue", "grant.add", "grant.list", "grant.revoke", "health",
    "health.cleanup", "observer.issue", "observer.revoke", "owner.credential", "principal.create",
    "principal.disable", "principal.enable", "principal.list", "rule.add", "rule.list",
    "rule.remove", "setting.audit", "setting.get", "setting.list", "setting.set", "start.list",
    "start_rule.add",
    "start_rule.list", "start_rule.remove", "starter.issue", "starter.revoke", "whoami",
  ]

  private func names(_ values: [String]) -> WireValue { .array(values.map { .string($0) }) }

  @Test func test_theOwner_getsTheDocumentWithNullsWhereNothingApplies() throws {
    let world = try makeWorld()

    let response = world.fixture.call("whoami", token: world.owner)

    #expect(
      response.result
        == .object([
          "version": .integer(1), "kind": .string("owner"), "principal_id": .null,
          "family": .null, "role": .null, "name": .null, "listening_since_ms": .null,
          "pending": .null,
          "rights": .object([
            "operations": names(Self.ownerOperations), "send_to_families": .null,
            "read_grants": .null,
          ]),
        ]), "\(String(describing: response))")
  }

  @Test func test_theObserver_getsTheDocumentWithItsOperationsOnly() throws {
    let world = try makeWorld()

    let response = world.fixture.call("whoami", token: world.observer)

    #expect(
      response.result
        == .object([
          "version": .integer(1), "kind": .string("observer"), "principal_id": .null,
          "family": .null, "role": .null, "name": .null, "listening_since_ms": .null,
          "pending": .null,
          "rights": .object([
            "operations": names(Self.observerOperations), "send_to_families": .null,
            "read_grants": .null,
          ]),
        ]), "\(String(describing: response))")
  }

  @Test func test_aPrincipal_getsItsOwnIdentityMailboxAndRights() throws {
    let world = try makeWorld()
    _ = world.fixture.call(
      "rule.add", token: world.owner, ["from": .string("A"), "to": .string("B")])
    _ = world.fixture.call(
      "grant.add", token: world.owner,
      [
        "reader_kind": .string("family"), "reader": .string("A"), "target_kind": .string("family"),
        "target": .string("B"),
      ])
    _ = world.fixture.call(
      "send", token: world.head.token,
      ["to": .array([.string(world.alpha.id)]), "subject": .string("s"), "body": .string("b")])

    let response = world.fixture.call("whoami", token: world.alpha.token)

    #expect(
      response.result
        == .object([
          "version": .integer(1), "kind": .string("principal"),
          "principal_id": .string(world.alpha.id), "family": .string("A"),
          "role": .string("agent"), "name": .string("alpha"), "listening_since_ms": .null,
          "pending": .integer(1),
          "rights": .object([
            "operations": names(Self.principalOperations),
            "send_to_families": names(["A", "B"]),
            "read_grants": .array([
              .object([
                "target_kind": .string("family"), "target": .string("B"),
                "expires_at_ms": .null,
              ])
            ]),
          ]),
        ]), "\(String(describing: response))")
  }

  @Test func test_aHeadHasTheRoleHead() throws {
    let world = try makeWorld()

    let response = world.fixture.call("whoami", token: world.head.token)

    #expect(try world.fixture.string(response, "role") == "head", "the role of the caller")
  }

  @Test func test_whatItAnswers_neverNamesAnotherPrincipal() throws {
    let world = try makeWorld()
    _ = world.fixture.call(
      "grant.add", token: world.owner,
      [
        "reader_kind": .string("principal"), "reader": .string(world.beta.id),
        "target_kind": .string("principal"), "target": .string(world.alpha.id),
      ])
    _ = world.fixture.call(
      "grant.add", token: world.owner,
      [
        "reader_kind": .string("family"), "reader": .string("B"), "target_kind": .string("global"),
      ])

    let document = "\(String(describing: world.fixture.call("whoami", token: world.alpha.token)))"

    for other in [world.beta.id, world.head.id, "beta", "alpha head"] {
      #expect(!document.contains(other), "the answer does not mention \(other)")
    }
    #expect(document.contains("\"read_grants\"") || document.contains("read_grants"), "grants key")
    #expect(!document.contains("global"), "a grant of family B is not alpha's")
  }

  @Test func test_listening_showsWhileAWaitOfTheCallerIsParked() async throws {
    let world = try makeWorld()
    let fixture = world.fixture
    let token = world.alpha.token
    let finished = DispatcherWhoAmITests.park(fixture, token: token)

    nonisolated(unsafe) let runtime = fixture.runtime
    let parked = await offPool { runtime.waitForParkedWaits(1, upTo: hangGuard) }
    #expect(parked, "the wait parked")
    let since = try fixture.field(fixture.call("whoami", token: token), "listening_since_ms")
    let betaView = try fixture.field(
      fixture.call("whoami", token: world.beta.token), "listening_since_ms")
    _ = fixture.call(
      "send", token: world.head.token,
      ["to": .array([.string(world.alpha.id)]), "subject": .string("s"), "body": .string("b")])
    _ = await signalled(finished)
    let after = try fixture.field(fixture.call("whoami", token: token), "listening_since_ms")

    guard case .integer = since else {
      Issue.record("the parked wait shows as listening: \(since)")
      return
    }
    #expect(betaView == .null, "another principal's wait is not the caller's")
    #expect(after == .null, "once the wait has ended it is not listening")
  }

  private static func park(_ fixture: ServiceFixture, token: String) -> DispatchSemaphore {
    let finished = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      _ = fixture.call("wait", token: token, ["timeout": .integer(900)])
      finished.signal()
    }
    return finished
  }

  @Test func test_pending_isTheCountOfTheCallersInbox() throws {
    let world = try makeWorld()
    for subject in ["one", "two", "three"] {
      _ = world.fixture.call(
        "send", token: world.head.token,
        [
          "to": .array([.string(world.alpha.id)]), "subject": .string(subject),
          "body": .string("b"),
        ]
      )
    }

    let pending = try world.fixture.field(
      world.fixture.call("whoami", token: world.alpha.token), "pending")
    let inbox = try world.fixture.field(
      world.fixture.call("inbox", token: world.alpha.token), "entries")

    guard case .array(let entries) = inbox else {
      Issue.record("the inbox has entries")
      return
    }
    #expect(pending == .integer(Int64(entries.count)), "whoami and inbox agree")
    #expect(entries.count == 3, "three messages wait")
  }

  @Test func test_noTokenAnUnknownTokenARevokedTokenAndADisabledPrincipal_areRefusedAsElsewhere()
    throws
  {
    let world = try makeWorld()
    let fixture = world.fixture
    _ = fixture.call("principal.disable", token: world.owner, ["principal": .string(world.beta.id)])
    let rotated = try fixture.string(fixture.call("owner.credential", token: world.owner), "token")

    #expect(fixture.call("whoami").failure?.code == .tokenRequired, "no token")
    #expect(
      fixture.call("whoami", token: String(repeating: "a", count: 43)).failure?.code
        == .unknownToken, "an unknown token")
    #expect(
      fixture.call("whoami", token: world.owner).failure?.code == .tokenRevoked,
      "the replaced owner token is revoked")
    #expect(
      fixture.call("whoami", token: world.beta.token).failure?.code == .principalDisabled,
      "a disabled principal")
    #expect(fixture.call("whoami", token: rotated).isSuccess, "the new owner token works")
  }

  @Test func test_everyAnswerIsRecordedInTheActivityLogOnce() throws {
    let world = try makeWorld()
    _ = world.fixture.call("whoami", token: world.alpha.token)

    let log = world.fixture.call("activity.list", token: world.owner)

    guard case .object(let fields)? = log.result, case .array(let records)? = fields["records"]
    else {
      Issue.record("the log has records")
      return
    }
    let mine = records.filter {
      guard case .object(let record) = $0 else { return false }
      return record["operation"] == .string("whoami") && record["outcome"] == .string("ok")
    }
    #expect(mine.count == 1, "one record of the call")
  }

  // MARK: - The listed operations are the ones the caller may call

  private func everyOperation(_ world: World) -> [(String, [String: WireValue])] {
    let target = WireValue.string(world.beta.id)
    return [
      ("send", ["to": .array([target]), "subject": .string("s"), "body": .string("b")]),
      ("inbox", [:]), ("read", ["id": .string("m1")]), ("acknowledge", ["id": .string("m1")]),
      ("wait", ["timeout": .integer(0)]), ("owner.credential", [:]),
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
      ("grant.revoke", ["id": .integer(1)]), ("grant.list", [:]),
      ("rule.add", ["from": .string("A"), "to": .string("B")]),
      ("rule.remove", ["from": .string("A"), "to": .string("B")]), ("rule.list", [:]),
      ("setting.get", ["key": .string("health.threshold")]),
      ("setting.set", ["key": .string("health.threshold"), "value": .integer(5)]),
      ("activity.list", [:]), ("health", [:]), ("health.cleanup", [:]), ("observer.issue", [:]),
      ("observer.revoke", [:]), ("whoami", [:]),
    ]
  }

  @Test func test_theOperationsADocumentLists_areExactlyThoseThatAreNotRefusedForTheKind() throws {
    let kinds: [(String, (World) -> String)] = [
      ("owner", { $0.owner }), ("observer", { $0.observer }), ("principal", { $0.alpha.token }),
    ]
    for (kind, token) in kinds {
      let probe = try makeWorld()
      let rights = try probe.fixture.field(
        probe.fixture.call("whoami", token: token(probe)), "rights")
      guard case .object(let object) = rights, case .array(let listed)? = object["operations"]
      else {
        Issue.record("\(kind): rights carry operations")
        continue
      }
      let allowed = Set(
        listed.compactMap { value -> String? in
          if case .string(let name) = value { return name }
          return nil
        })
      for (operation, arguments) in everyOperation(probe) {
        // A fresh store for each call, because some of them change what the next one needs.
        let world = try makeWorld()
        let response = world.fixture.call(operation, token: token(world), arguments)
        let wrongKind =
          response.failure?.code == .ownerRequired || response.failure?.code == .agentRequired
        #expect(
          wrongKind == !allowed.contains(operation),
          "\(kind) and \(operation): listed=\(allowed.contains(operation)), answer=\(String(describing: response.failure))"
        )
      }
      #expect(
        Set(listed.count == allowed.count ? allowed : []).count == listed.count,
        "\(kind): no operation is listed twice")
    }
  }
}
