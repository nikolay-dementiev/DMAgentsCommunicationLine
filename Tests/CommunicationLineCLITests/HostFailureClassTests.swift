import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// `agent add` and `family migrate` end with the status of the class of what failed, not with 1 for
/// everything.
struct HostFailureClassTests {
  /// One cause of the service and the code and status it must end with.
  struct Row: Sendable, CustomTestStringConvertible {
    let name: String
    let cause: ServiceCause
    let code: String
    let status: Int32
    var testDescription: String { name }
  }

  static let rows: [Row] = [
    Row(
      name: "authentication", cause: .refused(code: "unknown_token", message: "m"),
      code: "unknown_token", status: 4),
    Row(
      name: "permission", cause: .refused(code: "owner_required", message: "m"),
      code: "owner_required", status: 5),
    Row(
      name: "not found", cause: .refused(code: "unknown_principal", message: "m"),
      code: "unknown_principal", status: 6),
    Row(
      name: "invalid input", cause: .refused(code: "invalid_name", message: "m"),
      code: "invalid_name", status: 7),
    Row(
      name: "request", cause: .refused(code: "bad_request", message: "m"), code: "bad_request",
      status: 8),
    Row(
      name: "internal", cause: .refused(code: "internal", message: "m"), code: "internal",
      status: 1),
    Row(
      name: "unreachable", cause: .unreachable("no socket"), code: "service_unreachable",
      status: 3),
    Row(
      name: "path too long", cause: .pathTooLong("/long"), code: "socket_path_too_long", status: 1),
    Row(name: "invalid reply", cause: .invalidReply("junk"), code: "invalid_response", status: 8),
    Row(
      name: "a code this version does not know",
      cause: .refused(code: "from_the_future", message: "m"),
      code: "invalid_response", status: 8),
  ]

  private func run(_ arguments: [String], failing error: any Error) -> (
    status: Int32, err: String, out: String
  ) {
    let token = TokenFileFixture()
    defer { token.remove() }
    let harness = CLIHarness(host: FakeHost(result: .failure(error)))
    let status = harness.run(arguments + ["--token-file", token.path])
    return (status, harness.standardError, harness.standardOutput)
  }

  private static let agentAdd = [
    "agent", "add", "--store", "/s", "--family", "f", "--role", "agent", "--name", "n",
  ]
  private static let migrate = ["family", "migrate", "--store", "/s", "--plan", "/p.json"]

  private func code(of stderr: String) -> String? {
    guard let data = stderr.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let error = object["error"] as? [String: Any]
    else { return nil }
    return error["code"] as? String
  }

  @Test(arguments: rows)
  func test_agentAdd_aServiceCause_endsWithItsClassStatus(row: Row) {
    let setup: AgentSetupError
    switch row.cause {
    case .refused(let code, let message): setup = .serviceRefused(code: code, message: message)
    case .unreachable(let reason): setup = .unreachable(reason)
    case .pathTooLong(let path): setup = .pathTooLong(path)
    case .invalidReply(let what): setup = .invalidReply(what)
    }

    let result = run(Self.agentAdd, failing: setup)

    #expect(result.status == row.status, "\(row.name): status \(result.status)")
    #expect(result.out.isEmpty, "nothing on standard output")
    #expect(
      result.err.hasPrefix("commline: agent add failed: "), "the text is unchanged: \(result.err)")
  }

  @Test(arguments: rows)
  func test_agentAdd_aCauseAfterThePrincipalExisted_keepsItsClass(row: Row) {
    let inner: AgentSetupError
    switch row.cause {
    case .refused(let code, let message): inner = .serviceRefused(code: code, message: message)
    case .unreachable(let reason): inner = .unreachable(reason)
    case .pathTooLong(let path): inner = .pathTooLong(path)
    case .invalidReply(let what): inner = .invalidReply(what)
    }

    let result = run(
      Self.agentAdd,
      failing: AgentSetupError.afterCreating(inner, outcome: "principal p was disabled"))

    #expect(result.status == row.status, "\(row.name): status \(result.status)")
    #expect(
      result.err.contains("principal p was disabled"), "the outcome is still said: \(result.err)")
  }

  @Test(arguments: [
    AgentSetupError.filesystem("disk"), .notInstalled("/m"), .commandFileExists("/c"),
  ])
  func test_agentAdd_aMachineFailure_keepsStatus1(error: AgentSetupError) {
    let result = run(Self.agentAdd, failing: error)

    #expect(result.status == 1, "a machine failure is status 1")
  }

  @Test(arguments: rows)
  func test_familyMigrate_aPreflightCause_endsWithItsClassAndCode(row: Row) {
    let failure = FamilyMigrationError.preflightFailed([
      PreflightFailure("the manifest is missing"),
      PreflightFailure("the check failed", cause: row.cause),
    ])

    let result = run(Self.migrate + ["--json"], failing: failure)

    #expect(result.status == row.status, "\(row.name): status \(result.status)")
    #expect(code(of: result.err) == row.code, "\(row.name): \(result.err)")
    #expect(result.out.isEmpty, "nothing on standard output")
  }

  @Test(arguments: rows)
  func test_familyMigrate_aCreateCause_endsWithItsClass_andSaysWhatWasUndone(row: Row) {
    let failure = FamilyMigrationError.createFailed(
      agent: "b", cause: "the cause", rolledBack: ["a principal p disabled; files left: /f"],
      grants: [], serviceCause: row.cause)

    let result = run(Self.migrate + ["--json"], failing: failure)

    #expect(result.status == row.status, "\(row.name): status \(result.status)")
    #expect(code(of: result.err) == row.code, "\(row.name): \(result.err)")
    #expect(
      result.err.contains("p disabled"), "the undo list is in the one document: \(result.err)")
  }

  @Test(arguments: rows)
  func test_familyMigrate_aProofCause_endsWithItsClass(row: Row) {
    let failure = FamilyMigrationError.proofFailed(
      step: "listing", reason: "r", agents: [], serviceCause: row.cause)

    let result = run(Self.migrate + ["--json"], failing: failure)

    #expect(result.status == row.status, "\(row.name): status \(result.status)")
    #expect(code(of: result.err) == row.code, "\(row.name): \(result.err)")
  }

  @Test func test_familyMigrate_withNoServiceCause_keepsStatus1() {
    let preflight = FamilyMigrationError.preflightFailed([PreflightFailure("a file exists")])
    let proof = FamilyMigrationError.proofFailed(
      step: "files", reason: "r", agents: [], serviceCause: nil)
    let create = FamilyMigrationError.createFailed(
      agent: "a", cause: "disk", rolledBack: [], grants: [], serviceCause: nil)

    for (name, error) in [("preflight", preflight), ("proof", proof), ("create", create)] {
      let result = run(Self.migrate + ["--json"], failing: error)
      #expect(result.status == 1, "\(name): a machine failure is status 1")
      #expect(code(of: result.err) == "host_command_failed", "\(name): \(result.err)")
    }
  }

  @Test func test_familyMigrate_theFirstServiceCauseDecides() {
    let failure = FamilyMigrationError.preflightFailed([
      PreflightFailure("a file exists"),
      PreflightFailure("refused", cause: .refused(code: "owner_required", message: "m")),
      PreflightFailure("down", cause: .unreachable("x")),
    ])

    let result = run(Self.migrate + ["--json"], failing: failure)

    #expect(result.status == 5, "the first cause in the order of the checks decides")
    #expect(code(of: result.err) == "owner_required", "and gives the code: \(result.err)")
  }

  @Test func test_aRefusal_isNeverMappedToStatus1_unlessItsClassIsInternal() {
    for name in WireErrorCode.allCases {
      let result = run(
        Self.agentAdd, failing: AgentSetupError.serviceRefused(code: name.rawValue, message: "m"))
      let expected = CommandExitStatus(failureClass: name.errorClass).rawValue
      #expect(result.status == expected, "\(name.rawValue) ends with the status of its class")
      if name.errorClass != .internal {
        #expect(result.status != 1, "\(name.rawValue) is not mapped to 1")
      }
    }
  }
}
