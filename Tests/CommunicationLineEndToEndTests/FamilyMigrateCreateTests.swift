import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// The agents of a plan are created in plan order. A run that cannot finish leaves nothing enabled.
struct FamilyMigrateCreateTests {
  /// A foreign file appears at the mail command of `name` once the first credential was issued:
  /// after the checks, so only the creation can meet it. With `refuseDisable` the service also
  /// refuses to disable a principal.
  private func foreignFile(
    after world: FamilyMigrateWorld, named name: String, refuseDisable: Bool = false
  ) -> (any ServiceConnection) -> any ServiceConnection {
    let once = Once()
    let file = world.commandFile(name)
    return { inner in
      InterceptingConnection(
        inner,
        replace: { request in
          refuseDisable && request.operation == "principal.disable"
            ? .failure(code: .internal, message: "refused for the test") : nil
        },
        after: { request, _ in
          guard request.operation == "credential.issue", once.first() else { return }
          try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
          try? "mine".write(to: file, atomically: true, encoding: .utf8)
        })
    }
  }

  /// The error of a run that was expected to fail while it created agents.
  private func creationFailure(_ run: () async throws -> Void) async -> (
    agent: String, text: String
  )? {
    do {
      try await run()
      Issue.record("the run did not fail")
    } catch let error as FamilyMigrationError {
      if case .createFailed(let agent, _, _, _, _) = error { return (agent, "\(error)") }
      Issue.record("another migration error: \(error)")
    } catch {
      Issue.record("another error: \(error)")
    }
    return nil
  }

  @Test func test_everyAgentIsCreated_inPlanOrder_withItsFiles() async throws {
    let world = try await FamilyMigrateWorld()
    let plan = try FamilyPlan.parse(
      Data(
        """
        {"family": "example", "agents": [
          {"role": "agent", "name": "example-builder", "client": "claude-code"},
          {"role": "head", "name": "example-head", "client": "claude-code", "reads_family": true},
          {"role": "agent", "name": "example-reviewer"}]}
        """.utf8), file: "plan.json")

    let created = try world.migration().create(plan, ownerToken: world.ownerToken)

    #expect(
      created.map(\.name) == ["example-builder", "example-head", "example-reviewer"],
      "the order of the plan")
    #expect(
      try world.principals(family: "example").allSatisfy { $0["enabled"] == .bool(true) },
      "every principal is enabled")
    #expect(created.map { $0.commandFile != nil } == [true, true, false], "a file per client")
    for agent in created {
      #expect(
        FileManager.default.fileExists(atPath: agent.tokenFile), "\(agent.name) has a token file")
    }
  }

  @Test func test_aFailureAfterTheHead_disablesEveryPrincipalOfTheRun_andNamesThem() async throws {
    let world = try await FamilyMigrateWorld()
    let migration = world.migration(wrapping: foreignFile(after: world, named: "example-builder"))

    let failure = await creationFailure {
      _ = try migration.create(world.plan(), ownerToken: world.ownerToken)
    }

    let principals = try world.principals(family: "example")
    #expect(failure?.agent == "example-builder", "the agent that could not be made is named")
    #expect(principals.count == 1, "only the head was ever created")
    #expect(
      principals.allSatisfy { $0["enabled"] == .bool(false) },
      "no principal of the run stays enabled")
    guard case .string(let headID)? = principals.first?["id"] else {
      Issue.record("the head has an id")
      return
    }
    #expect(failure?.text.contains(headID) == true, "the error names the disabled principal")
    #expect(
      failure?.text.contains(world.layout.storeFolder.path + "/agents/\(headID).token") == true,
      "and the files left behind")
    #expect(
      try String(contentsOf: world.commandFile("example-builder"), encoding: .utf8) == "mine",
      "the foreign file is untouched")
  }

  @Test func test_whenDisablingIsRefused_theErrorSaysThePrincipalIsStillEnabled() async throws {
    let world = try await FamilyMigrateWorld()
    let migration = world.migration(
      wrapping: foreignFile(after: world, named: "example-builder", refuseDisable: true))

    let failure = await creationFailure {
      _ = try migration.create(world.plan(), ownerToken: world.ownerToken)
    }

    #expect(
      failure?.text.contains("still enabled") == true, "the truth is told: \(failure?.text ?? "")")
    #expect(
      try world.principals(family: "example").allSatisfy { $0["enabled"] == .bool(true) },
      "the principal really is enabled, so the error was right")
  }

  @Test func test_aFailureOnTheFirstAgent_hasNothingToRollBack() async throws {
    let world = try await FamilyMigrateWorld()
    let head = world.commandFile("example-head")
    try FileManager.default.createDirectory(
      at: head.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "mine".write(to: head, atomically: true, encoding: .utf8)

    let failure = await creationFailure {
      _ = try world.migration().create(world.plan(), ownerToken: world.ownerToken)
    }

    #expect(failure?.agent == "example-head", "the head is the one named")
    #expect(try world.principals(family: "example").isEmpty, "no principal was created")
  }

  @Test func test_aRefusedGrant_disablesEveryPrincipalOfTheRun() async throws {
    let world = try await FamilyMigrateWorld()
    let refusing: (any ServiceConnection) -> any ServiceConnection = { inner in
      InterceptingConnection(
        inner,
        replace: { request in
          request.operation == "grant.add"
            ? .failure(code: .internal, message: "refused for the test") : nil
        })
    }

    let failure = await creationFailure {
      _ = try world.migration(wrapping: refusing).create(
        world.plan(), ownerToken: world.ownerToken)
    }

    #expect(failure?.agent == "example-head", "the agent whose grant was refused")
    #expect(failure?.text.contains("grant.add") == true, "and what was refused")
    let principals = try world.principals(family: "example")
    #expect(principals.count == 1, "nothing was created after it")
    #expect(principals.allSatisfy { $0["enabled"] == .bool(false) }, "and it is disabled")
  }

  @Test func test_aFailureAfterAGrant_revokesTheGrantOfTheRun() async throws {
    let world = try await FamilyMigrateWorld()
    let migration = world.migration(wrapping: foreignFile(after: world, named: "example-builder"))

    _ = await creationFailure {
      _ = try migration.create(world.plan(), ownerToken: world.ownerToken)
    }

    let grants = try world.grants()
    #expect(grants.count == 1, "the grant of the head was made")
    #expect(grants.allSatisfy { $0["revoked"] == .bool(true) }, "and is revoked: \(grants)")
  }

  /// Two live grants the run has nothing to do with: one in its own family and one on another.
  private func unrelatedGrants(_ world: FamilyMigrateWorld) throws -> [Int64] {
    let service = SocketServiceConnection(socketPath: world.layout.socketURL.path)
    func ask(_ operation: String, _ arguments: [String: WireValue]) throws -> [String: WireValue] {
      let response = try service.exchange(
        WireRequest(token: world.ownerToken, operation: operation, arguments: arguments))
      guard case .object(let fields)? = response.result else {
        throw ProcessError.didNotStart("\(operation) answered: \(response)")
      }
      return fields
    }
    let neighbour = try ask(
      "principal.create", ["family": .string("example"), "name": .string("example-old")])
    let outsider = try ask(
      "principal.create", ["family": .string("other"), "name": .string("other-old")])
    return try [(neighbour, "example"), (outsider, "other")].map { principal, family in
      let made = try ask(
        "grant.add",
        [
          "reader_kind": .string("principal"), "reader": try #require(principal["id"]),
          "target_kind": .string("family"), "target": .string(family),
        ])
      guard case .integer(let id)? = made["id"] else {
        throw ProcessError.didNotStart("grant.add answered without an id")
      }
      return id
    }
  }

  @Test func test_aFailedRun_leavesTheGrantsOfOthersLive() async throws {
    let world = try await FamilyMigrateWorld()
    let others = try unrelatedGrants(world)

    _ = await creationFailure {
      _ = try world.migration(wrapping: foreignFile(after: world, named: "example-builder"))
        .create(world.plan(), ownerToken: world.ownerToken)
    }

    let grants = try world.grants()
    #expect(grants.count == 3, "the two of others and the one of the run")
    for grant in grants {
      guard case .integer(let id)? = grant["id"] else {
        Issue.record("a grant has an id")
        continue
      }
      #expect(
        grant["revoked"] == .bool(!others.contains(id)),
        "only the grant of the run is revoked: \(grant)")
    }
  }

  /// A run that fails after the grant of the head, while the service refuses one operation.
  private func grantsAfterFailure(refusing operation: String) async throws -> (
    reported: [RunGrant], held: [[String: WireValue]], text: String
  ) {
    let world = try await FamilyMigrateWorld()
    let foreign = foreignFile(after: world, named: "example-builder")
    var reported: [RunGrant] = []
    var text = ""
    do {
      _ = try world.migration(wrapping: { inner in
        foreign(
          InterceptingConnection(
            inner,
            replace: { request in
              request.operation == operation
                ? .failure(code: .internal, message: "refused for the test") : nil
            }))
      }).create(world.plan(), ownerToken: world.ownerToken)
      Issue.record("the run did not fail")
    } catch let error as FamilyMigrationError {
      reported = error.grants
      text = "\(error)"
    }
    return (reported, try world.grants(), text)
  }

  @Test func test_whenTheGrantsCannotBeListed_theOneTheRunHoldsIsRevokedAllTheSame() async throws {
    let run = try await grantsAfterFailure(refusing: "grant.list")

    #expect(run.reported.map(\.revoked) == [true], "reported as revoked: \(run.reported)")
    #expect(!run.text.contains("may exist"), "nothing is unknown: \(run.text)")
  }

  @Test func test_aRevocationThatIsRefused_isReportedAsNotRevoked() async throws {
    let run = try await grantsAfterFailure(refusing: "grant.revoke")

    #expect(run.reported.map(\.revoked) == [false], "reported as live: \(run.reported)")
    #expect(run.held.map { $0["revoked"] } == [.bool(false)], "and it is")
    #expect(run.text.contains("is still there"), "the sentence says so: \(run.text)")
  }

  /// The service makes the grant and the answer never arrives.
  private func losingTheGrantReply(listRefused: Bool)
    -> (any ServiceConnection) -> any ServiceConnection
  {
    { inner in LostGrantReply(inner: inner, listRefused: listRefused) }
  }

  @Test func test_aGrantWhoseReplyIsLost_isRevokedWithTheRest() async throws {
    let world = try await FamilyMigrateWorld()

    let failure = await creationFailure {
      _ = try world.migration(wrapping: losingTheGrantReply(listRefused: false)).create(
        world.plan(), ownerToken: world.ownerToken)
    }

    let grants = try world.grants()
    #expect(grants.count == 1, "the service had made it")
    #expect(grants.allSatisfy { $0["revoked"] == .bool(true) }, "and it is revoked: \(grants)")
    #expect(failure?.text.contains("revoked") == true, "the error says so: \(failure?.text ?? "")")
  }

  @Test func test_whenTheGrantsCannotBeListed_theErrorSaysAReadGrantMayExist() async throws {
    let world = try await FamilyMigrateWorld()

    let failure = await creationFailure {
      _ = try world.migration(wrapping: losingTheGrantReply(listRefused: true)).create(
        world.plan(), ownerToken: world.ownerToken)
    }

    let id = try #require(try world.principals(family: "example").first?["id"])
    guard case .string(let principal) = id else {
      Issue.record("a principal has an id")
      return
    }
    let text = failure?.text ?? ""
    #expect(
      text.contains("read grant") && text.contains("may exist") && text.contains(principal)
        && text.contains("commline grant list"), "who, what and how to look: \(text)")
  }
}

private struct LostGrantReply: ServiceConnection {
  struct Lost: Error {}

  let inner: any ServiceConnection
  let listRefused: Bool

  func exchange(_ request: WireRequest) throws -> WireResponse {
    if listRefused && request.operation == "grant.list" {
      return .failure(code: .internal, message: "refused for the test")
    }
    let response = try inner.exchange(request)
    if request.operation == "grant.add" { throw Lost() }
    return response
  }
}
