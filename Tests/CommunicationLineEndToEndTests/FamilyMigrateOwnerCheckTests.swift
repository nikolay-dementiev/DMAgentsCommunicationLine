import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// What the preflight of `family migrate` says about a token that is not the owner's, or a service
/// that does not answer. The words and the cause of each case are pinned, because the way the
/// check asks the service may change and the answer to the owner must not.
struct FamilyMigrateOwnerCheckTests {
  private struct Throwing: ServiceConnection {
    let error: any Error
    func exchange(_ request: WireRequest) throws -> WireResponse { throw error }
  }

  private func call(
    _ world: FamilyMigrateWorld, _ operation: String, token: String,
    _ arguments: [String: WireValue] = [:]
  ) throws -> WireResponse {
    try SocketServiceConnection(socketPath: world.layout.socketURL.path).exchange(
      WireRequest(token: token, operation: operation, arguments: arguments))
  }

  private func string(_ response: WireResponse, _ key: String) throws -> String {
    guard case .object(let fields)? = response.result, case .string(let value)? = fields[key]
    else { throw ProcessError.didNotStart("no \(key) in \(response)") }
    return value
  }

  private func agentToken(_ world: FamilyMigrateWorld) throws -> (token: String, id: String) {
    let created = try call(
      world, "principal.create", token: world.ownerToken,
      ["family": .string("other"), "role": .string("agent"), "name": .string("probe")])
    let id = try string(created, "id")
    let issued = try call(
      world, "credential.issue", token: world.ownerToken, ["principal": .string(id)])
    return (try string(issued, "token"), id)
  }

  private func preflight(
    _ world: FamilyMigrateWorld, token: String,
    wrapping wrap: @escaping (any ServiceConnection) -> any ServiceConnection = { $0 }
  ) throws -> [PreflightFailure] {
    do {
      try world.migration(wrapping: wrap).preflight(world.plan(), ownerToken: token)
      Issue.record("the checks passed")
    } catch FamilyMigrationError.preflightFailed(let failures) {
      return failures
    }
    return []
  }

  private func refused(_ code: String, _ message: String) -> [PreflightFailure] {
    [
      PreflightFailure(
        "the owner token was refused: \(code): \(message)",
        cause: .refused(code: code, message: message))
    ]
  }

  @Test func test_anAgentToken_isRefusedAsNotTheOwners() async throws {
    let world = try await FamilyMigrateWorld.make()

    let reported = try preflight(world, token: try agentToken(world).token)

    #expect(reported == refused("owner_required", "the owner token is required"), "\(reported)")
  }

  @Test func test_anObserverToken_isRefusedAsNotTheOwners() async throws {
    let world = try await FamilyMigrateWorld.make()
    let observer = try string(
      try call(world, "observer.issue", token: world.ownerToken), "token")

    let reported = try preflight(world, token: observer)

    #expect(reported == refused("owner_required", "the owner token is required"), "\(reported)")
  }

  @Test func test_aRevokedOwnerToken_isRefusedAsRevoked() async throws {
    let world = try await FamilyMigrateWorld.make()
    _ = try call(world, "owner.credential", token: world.ownerToken)

    let reported = try preflight(world, token: world.ownerToken)

    #expect(reported == refused("token_revoked", "the token was revoked"), "\(reported)")
  }

  @Test func test_aDisabledAgentToken_isRefusedAsDisabled() async throws {
    let world = try await FamilyMigrateWorld.make()
    let agent = try agentToken(world)
    _ = try call(
      world, "principal.disable", token: world.ownerToken, ["principal": .string(agent.id)])

    let reported = try preflight(world, token: agent.token)

    #expect(reported == refused("principal_disabled", "the principal is disabled"), "\(reported)")
  }

  @Test func test_aTokenTheServiceDoesNotKnow_isRefusedAsUnknown() async throws {
    let world = try await FamilyMigrateWorld.make()

    let reported = try preflight(world, token: "not-a-token")

    #expect(reported == refused("unknown_token", "the token is not known"), "\(reported)")
  }

  @Test func test_aServiceThatIsNotReachable_isReportedAsUnreachable() async throws {
    let world = try await FamilyMigrateWorld.make()

    let reported = try preflight(world, token: world.ownerToken) { _ in
      Throwing(error: ServiceConnectionError.unreachable("no socket"))
    }

    #expect(
      reported == [
        PreflightFailure(
          "the service is not reachable: no socket", cause: .unreachable("no socket"))
      ], "\(reported)")
  }

  @Test func test_anAnswerThatIsNotAResponse_isReportedAsInvalid() async throws {
    let world = try await FamilyMigrateWorld.make()

    let reported = try preflight(world, token: world.ownerToken) { _ in
      Throwing(error: ServiceConnectionError.invalidResponse)
    }

    #expect(reported.count == 1, "one failure: \(reported)")
    #expect(reported.first?.cause == .invalidReply("invalidResponse"), "\(reported)")
    #expect(
      reported.map(\.text) == ["the service answered with something unexpected: invalidResponse"],
      "\(reported)")
  }

  private struct Canned: ServiceConnection {
    let response: WireResponse
    func exchange(_ request: WireRequest) throws -> WireResponse { response }
  }

  @Test func test_aServiceThatDoesNotKnowWhoami_isNamedAsOlder_notAsARefusedToken() async throws {
    let world = try await FamilyMigrateWorld.make()

    let reported = try preflight(world, token: world.ownerToken) { _ in
      Canned(response: .failure(code: .badRequest, message: "unknown operation whoami"))
    }

    #expect(
      reported
        == [
          PreflightFailure(
            "the service does not know whoami: it is older than this commline; restart it "
              + "with the version that was installed with this commline",
            cause: .refused(code: "bad_request", message: "unknown operation whoami"))
        ], "the version mismatch is named: \(reported)")
  }

  @Test func test_aWhoamiAnswerOfAnUnknownKind_isAnUnexpectedAnswer_notARefusal() async throws {
    let world = try await FamilyMigrateWorld.make()

    let reported = try preflight(world, token: world.ownerToken) { _ in
      Canned(response: .success(.object(["kind": .string("robot")])))
    }

    #expect(
      reported.first?.cause == .invalidReply("the whoami answer has an unknown kind: robot"),
      "an unknown kind is an invalid reply: \(reported)")
  }
}
