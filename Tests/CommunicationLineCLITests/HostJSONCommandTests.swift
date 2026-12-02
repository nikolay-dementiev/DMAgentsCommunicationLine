import CommunicationLineCLI
import CommunicationLineInstall
import Foundation
import Testing

/// `install`, `uninstall`, `owner recover` and `agent add` take `--json`: the host prints one line
/// of JSON in the place of its text lines, and a failure is the error document.
struct HostJSONCommandTests {
  private struct Refused: Error, CustomStringConvertible {
    var description: String { "refused for a reason" }
  }

  private static let commands: [(name: String, arguments: [String])] = [
    ("install", ["install"]),
    ("uninstall", ["uninstall"]),
    ("owner recover", ["owner", "recover"]),
    (
      "agent add",
      ["agent", "add", "--store", "/s", "--family", "f", "--role", "agent", "--name", "n"]
    ),
  ]

  private func run(_ arguments: [String], host: FakeHost) -> (
    status: Int32, out: String, err: String, host: FakeHost
  ) {
    let token = TokenFileFixture()
    defer { token.remove() }
    let withToken =
      arguments.first == "agent" ? arguments + ["--token-file", token.path] : arguments
    let harness = CLIHarness(host: host)
    let status = harness.run(withToken)
    return (status, harness.standardOutput, harness.standardError, host)
  }

  @Test(arguments: commands)
  func test_withJSON_theHostIsAskedForJSON_andItsLineIsPrintedAlone(
    command: (name: String, arguments: [String])
  ) {
    let result = run(
      command.arguments + ["--json"],
      host: FakeHost(result: .success(["{\"version\":1}"])))

    #expect(result.status == 0, "\(command.name): exit 0")
    #expect(result.host.jsonAsked[command.name] == true, "\(command.name): the host builds JSON")
    #expect(result.out == "{\"version\":1}\n", "\(command.name): the one line: \(result.out)")
    #expect(result.err.isEmpty, "\(command.name): nothing on standard error")
  }

  @Test(arguments: commands)
  func test_withoutJSON_theHostIsAskedForText(command: (name: String, arguments: [String])) {
    let result = run(command.arguments, host: FakeHost(result: .success(["a text line"])))

    #expect(result.host.jsonAsked[command.name] == false, "\(command.name): text as before")
    #expect(result.out == "a text line\n", "\(command.name): the text is printed unchanged")
  }

  @Test(arguments: commands)
  func test_aFailureUnderJSON_isOneErrorDocument(command: (name: String, arguments: [String])) {
    let result = run(command.arguments + ["--json"], host: FakeHost(result: .failure(Refused())))

    #expect(result.status == 1, "\(command.name): a failed host command is status 1")
    #expect(result.out.isEmpty, "\(command.name): nothing on standard output")
    #expect(
      result.err
        == "{\"error\":{\"code\":\"host_command_failed\",\"message\":\"\(command.name) failed: "
        + "refused for a reason\"}}\n",
      "\(command.name): one document: \(result.err)")
  }

  @Test(arguments: HostFailureClassTests.rows)
  func test_agentAdd_underJSON_aServiceCauseGivesItsCodeAndStatus(row: HostFailureClassTests.Row) {
    let setup: AgentSetupError
    switch row.cause {
    case .refused(let code, let message): setup = .serviceRefused(code: code, message: message)
    case .unreachable(let reason): setup = .unreachable(reason)
    case .pathTooLong(let path): setup = .pathTooLong(path)
    case .invalidReply(let what): setup = .invalidReply(what)
    }

    let result = run(
      Self.commands[3].arguments + ["--json"], host: FakeHost(result: .failure(setup)))

    #expect(result.status == row.status, "\(row.name): status \(result.status)")
    #expect(
      result.err.hasPrefix("{\"error\":{\"code\":\"\(row.code)\""),
      "\(row.name): the code is in the document: \(result.err)")
  }
}
