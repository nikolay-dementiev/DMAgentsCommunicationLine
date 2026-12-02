import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// What a failed `agent add` keeps of the cause: the class of a service failure must reach the
/// command line, so it is a value and not only a sentence.
struct AgentSetupCauseTests {
  private static let owner = "owner-token-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"

  private final class Service: ServiceConnection, @unchecked Sendable {
    let answer: @Sendable (WireRequest) throws -> WireResponse
    init(_ answer: @escaping @Sendable (WireRequest) throws -> WireResponse) {
      self.answer = answer
    }
    func exchange(_ request: WireRequest) throws -> WireResponse { try answer(request) }
  }

  private func add(
    blockingTheAgentsFolder: Bool = false,
    _ answer: @escaping @Sendable (WireRequest) throws -> WireResponse
  ) throws -> AgentSetupError? {
    let home = try TemporaryHome()
    let layout = HostLayout(home: home.url)
    try FileManager.default.createDirectory(
      at: layout.storeFolder, withIntermediateDirectories: true)
    if blockingTheAgentsFolder {
      // A file where the folder of the token files must go, so that writing them fails.
      FileManager.default.createFile(
        atPath: layout.storeFolder.appendingPathComponent("agents").path, contents: Data())
    }
    let setup = AgentSetup(
      layout: layout, storeFolder: layout.storeFolder,
      manifest: FileManifestListing(manifestURL: layout.manifestURL),
      connect: { _ in Service(answer) })
    do {
      _ = try setup.add(
        AgentRequest(family: "ops", role: "agent", name: "alice", client: nil),
        ownerToken: Self.owner)
      Issue.record("the add did not fail")
    } catch let error as AgentSetupError {
      return error
    } catch {
      Issue.record("another error: \(error)")
    }
    return nil
  }

  @Test func test_add_anUnreachableService_isUnreachable_notAnUnexpectedAnswer() throws {
    let error = try add { _ in throw ServiceConnectionError.unreachable("no socket") }

    #expect(error == .unreachable("no socket"), "the class is kept: \(String(describing: error))")
    #expect(
      "\(error!)" == "the service is not reachable: no socket", "the sentence says what failed")
  }

  @Test func test_add_aSocketPathThatIsTooLong_isPathTooLong() throws {
    let error = try add { _ in throw ServiceConnectionError.pathTooLong("/long") }

    #expect(error == .pathTooLong("/long"), "the class is kept: \(String(describing: error))")
  }

  @Test func test_add_garbageFromTheService_isAnInvalidReply() throws {
    let error = try add { _ in throw ServiceConnectionError.invalidResponse }

    guard case .invalidReply? = error else {
      Issue.record("not an invalid reply: \(String(describing: error))")
      return
    }
  }

  @Test func test_add_aRefusedCredential_keepsTheRefusal_andSaysThePrincipalWasDisabled() throws {
    let error = try add { request in
      switch request.operation {
      case "principal.create": return .success(.object(["id": .string("p-1")]))
      case "credential.issue": return .failure(code: .principalDisabled, message: "off")
      default: return .success()
      }
    }

    #expect(
      error
        == .afterCreating(
          .serviceRefused(code: "principal_disabled", message: "off"),
          outcome: "principal p-1 was created and then disabled"),
      "the refusal is a value: \(String(describing: error))")
    #expect(
      "\(error!)"
        == "the service refused: principal_disabled: off; principal p-1 was created and then disabled",
      "the sentence does not call a service refusal a file error")
    #expect(
      error?.serviceCause == .refused(code: "principal_disabled", message: "off"),
      "the cause reaches the command line")
  }

  @Test func test_add_aFileFailureAfterTheCredential_staysAFileError() throws {
    let error = try add(blockingTheAgentsFolder: true) { request in
      switch request.operation {
      case "principal.create": return .success(.object(["id": .string("p-1")]))
      case "credential.issue": return .success(.object(["token": .string("t")]))
      default: return .success()
      }
    }

    #expect(error?.serviceCause == nil, "a file failure has no service cause")
    #expect(
      "\(error!)".hasPrefix("a file could not be written: "),
      "the file error keeps its sentence: \(String(describing: error))")
  }
}
