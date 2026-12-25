import CommunicationLineCLI
import CommunicationLineWire
import Foundation
import Testing

struct WhoAmICommandTests {
  private let store = ["--store", "/tmp/cl-store"]

  private func run(
    _ arguments: [String],
    answer: @escaping @Sendable (WireRequest) throws -> WireResponse = { _ in .success() }
  ) -> (status: Int32, harness: CLIHarness) {
    let harness = CLIHarness(stdin: "tok-0123456789\n", answer: answer)
    return (harness.run(store + arguments), harness)
  }

  private static func rights(
    operations: [String], sendTo: [String]?, grants: [WireValue]?
  ) -> WireValue {
    .object([
      "operations": .array(operations.map { .string($0) }),
      "send_to_families": sendTo.map { .array($0.map { .string($0) }) } ?? .null,
      "read_grants": grants.map { .array($0) } ?? .null,
    ])
  }

  private static let principal = WireValue.object([
    "version": .integer(1), "kind": .string("principal"), "principal_id": .string("p1"),
    "family": .string("A"), "role": .string("agent"), "name": .string("alpha agent"),
    "listening_since_ms": .integer(1_800_000_000_000), "pending": .integer(2),
    "rights": rights(
      operations: ["inbox", "send", "whoami"], sendTo: ["A", "B"],
      grants: [
        .object([
          "target_kind": .string("family"), "target": .string("B"),
          "expires_at_ms": .integer(1_800_000_999_000),
        ]),
        .object([
          "target_kind": .string("global"), "target": .null, "expires_at_ms": .null,
        ]),
      ]),
  ])

  private static let notListening = WireValue.object([
    "version": .integer(1), "kind": .string("principal"), "principal_id": .string("p2"),
    "family": .string("A"), "role": .string("head"), "name": .string("alpha head"),
    "listening_since_ms": .null, "pending": .integer(0),
    "rights": rights(operations: ["whoami"], sendTo: ["A"], grants: []),
  ])

  private static let unlabelled = WireValue.object([
    "version": .integer(1), "kind": .string("principal"), "principal_id": .string("p3"),
    "family": .string("A"), "role": .null, "name": .string("plain"),
    "listening_since_ms": .null, "pending": .integer(0),
    "rights": rights(operations: ["whoami"], sendTo: ["A"], grants: []),
  ])

  private static let owner = WireValue.object([
    "version": .integer(1), "kind": .string("owner"), "principal_id": .null, "family": .null,
    "role": .null, "name": .null, "listening_since_ms": .null, "pending": .null,
    "rights": rights(operations: ["health", "whoami"], sendTo: nil, grants: nil),
  ])

  @Test func test_whoami_asksTheServiceWithNoArguments() {
    let outcome = run(["whoami"]) { _ in .success(Self.principal) }

    #expect(outcome.status == 0, "the command succeeds")
    #expect(outcome.harness.connection.requests.first?.operation == "whoami", "the operation")
    #expect(outcome.harness.connection.requests.first?.arguments.isEmpty == true, "no arguments")
    #expect(outcome.harness.connection.requests.first?.token == "tok-0123456789", "the token")
  }

  @Test func test_whoami_printsOneLinePerFact_forAPrincipal() {
    let outcome = run(["whoami"]) { _ in .success(Self.principal) }

    #expect(
      outcome.harness.standardOutput
        == """
        kind: principal
        id: p1
        family: A
        role: agent
        name: alpha agent
        listening: since 1800000000000
        pending: 2
        operations: inbox, send, whoami
        send to: A, B
        read grant: family B until 1800000999000
        read grant: global until never

        """,
      "every fact on its own line, rights last")
  }

  @Test func test_whoami_printsNoRoleLine_forAPrincipalWithoutARole() {
    let outcome = run(["whoami"]) { _ in .success(Self.unlabelled) }

    #expect(outcome.status == 0, "a null role is not a problem: \(outcome.harness.standardError)")
    #expect(
      outcome.harness.standardOutput.hasPrefix("kind: principal\nid: p3\nfamily: A\nname: plain\n"),
      "the lines without a role: \(outcome.harness.standardOutput)")
  }

  @Test func test_whoami_saysNoWhenThePrincipalIsNotListening_andNoGrantsPrintNoLines() {
    let outcome = run(["whoami"]) { _ in .success(Self.notListening) }

    #expect(
      outcome.harness.standardOutput
        == """
        kind: principal
        id: p2
        family: A
        role: head
        name: alpha head
        listening: no
        pending: 0
        operations: whoami
        send to: A

        """,
      "listening: no, and no read grant line without a grant")
  }

  @Test func test_whoami_printsOnlyKindAndOperations_forTheOwner() {
    let outcome = run(["whoami"]) { _ in .success(Self.owner) }

    #expect(
      outcome.harness.standardOutput == "kind: owner\noperations: health, whoami\n",
      "no line for what does not apply")
  }

  @Test func test_whoami_json_isTheDocumentOfTheService() throws {
    let outcome = run(["--json", "whoami"]) { _ in .success(Self.principal) }

    let decoded = try JSONSerialization.jsonObject(with: Data(outcome.harness.standardOutput.utf8))
    let object = try #require(decoded as? [String: Any], "an object")
    #expect(object["version"] as? Int == 1, "the version")
    #expect(object["kind"] as? String == "principal", "the kind")
    #expect(object["pending"] as? Int == 2, "the pending count")
    let rights = try #require(object["rights"] as? [String: Any], "the rights object")
    #expect(rights["send_to_families"] as? [String] == ["A", "B"], "the send families")
  }

  @Test func test_whoami_refusedToken_exitsWithTheClassOfTheRefusal() {
    let outcome = run(["whoami"]) { _ in
      .failure(code: .unknownToken, message: "the token is not known")
    }

    #expect(outcome.status != 0, "a refusal is not success")
    #expect(outcome.harness.standardOutput.isEmpty, "nothing on standard output")
    #expect(outcome.harness.standardError.contains("the token is not known"), "the message")
  }

  @Test func test_whoami_takesNoOption_andItsHelpNamesEveryKindOfToken() {
    let rejected = run(["whoami", "--family", "A"])
    let help = run(["whoami", "--help"])

    #expect(rejected.status == CommandExitStatus.usage.rawValue, "an option it does not have")
    #expect(
      help.harness.standardOutput.contains("any token"),
      "the help says any token works: a principal's, the owner's, the observer's or the starter's")
  }

  private static func broken(_ change: (inout [String: WireValue]) -> Void) -> WireValue {
    guard case .object(var fields) = principal else { return principal }
    change(&fields)
    return .object(fields)
  }

  @Test func test_whoami_aMalformedDocument_isAProtocolError_andPrintsNothing() {
    let documents: [(String, WireValue)] = [
      ("version 2", Self.broken { $0["version"] = .integer(2) }),
      ("no kind", Self.broken { $0["kind"] = nil }),
      ("unknown kind", Self.broken { $0["kind"] = .string("robot") }),
      ("listening is a string", Self.broken { $0["listening_since_ms"] = .string("1") }),
      ("pending is a string", Self.broken { $0["pending"] = .string("2") }),
      ("no rights", Self.broken { $0["rights"] = nil }),
      (
        "expiry is a string",
        Self.broken {
          $0["rights"] = Self.rights(
            operations: ["whoami"], sendTo: ["A"],
            grants: [
              .object([
                "target_kind": .string("global"), "target": .null,
                "expires_at_ms": .string("1"),
              ])
            ])
        }
      ),
    ]

    for (name, document) in documents {
      let outcome = run(["whoami"]) { _ in .success(document) }
      #expect(
        outcome.status == CommandExitStatus.protocolError.rawValue,
        "\(name) is a protocol error")
      #expect(outcome.harness.standardOutput.isEmpty, "\(name) prints nothing")
    }
  }
}
