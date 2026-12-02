import CommunicationLineCLI
import CommunicationLineInstall
import Foundation
import Testing

/// `agent check` hands the agent's token and the folders to the host, prints what the host says,
/// and ends with 12 when a checked file is not the same. That exit is an outcome, like the one of
/// a `wait` that timed out, and not a failure.
struct AgentCheckCommandTests {
  private func run(
    _ extra: [String] = [], host: FakeHost = FakeHost(result: .success(["instruction: same"])),
    file: TokenFileFixture = TokenFileFixture(token: "agent-tok-0123456789")
  ) -> (status: Int32, harness: CLIHarness) {
    defer { file.remove() }
    let harness = CLIHarness(host: host)
    let status = harness.run(
      ["--store", "/tmp/cl-store", "--token-file", file.path, "agent", "check"] + extra)
    return (status, harness)
  }

  @Test func test_agentCheck_handsTheTokenAndTheFoldersToTheHost() {
    let outcome = run(["--client", "claude-code", "--home", "/tmp/h"])

    #expect(outcome.status == 0, "every file is the same")
    #expect(
      outcome.harness.host.checks == [
        FakeHost.CheckCall(
          store: "/tmp/cl-store", home: "/tmp/h", agentToken: "agent-tok-0123456789",
          client: .claudeCode, asJSON: false)
      ], "the store, the token read from its file, the home and the client")
    #expect(outcome.harness.standardOutput == "instruction: same\n", "the host's lines")
    #expect(outcome.harness.standardError.isEmpty, "nothing on standard error")
    #expect(outcome.harness.connectedSockets.isEmpty, "the command does not open the socket itself")
  }

  @Test func test_agentCheck_withoutAClientOrAHome_asksForNeither() {
    let outcome = run()

    #expect(outcome.harness.host.checks.first?.client == nil, "no client")
    #expect(outcome.harness.host.checks.first?.home == nil, "no home")
  }

  @Test func test_agentCheck_json_isAskedOfTheHost() {
    let outcome = run(["--json"])

    #expect(outcome.harness.host.checks.first?.asJSON == true, "the host is asked for the document")
  }

  @Test(arguments: [false, true])
  func test_aFileThatIsNotTheSame_endsWith12_andPrintsOnStandardOutputOnly(asJSON: Bool) {
    let host = FakeHost(result: .success(["instruction: differs"]), allSame: false)

    let outcome = run(asJSON ? ["--json"] : [], host: host)

    #expect(outcome.status == 12, "the status of files that differ")
    #expect(outcome.status == CommandExitStatus.filesDiffer.rawValue, "it is the named status")
    #expect(outcome.harness.standardOutput == "instruction: differs\n", "the report is the output")
    #expect(outcome.harness.standardError.isEmpty, "an outcome is not an error: nothing on stderr")
  }

  @Test func test_status12_hasANameAndAMeaning_andIsInTheTable() {
    #expect(CommandExitStatus.filesDiffer.rawValue == 12, "twelve")
    #expect(CommandExitStatus.filesDiffer.name == "files_differ", "its name")
    #expect(
      CommandExitStatus.filesDiffer.meaning.contains("agent check"), "its meaning names the command"
    )
    #expect(
      CommandExitStatus.allCases.map(\.rawValue) == Array(0...12),
      "the table is 0 to 12 without a gap")
  }

  // MARK: - Usage

  @Test func test_agentCheck_badCommandLines_areUsageErrors_andCheckNothing() {
    let bad: [[String]] = [["--client", "vim"], ["extra"], ["--family", "ops"], ["--dry-run"]]
    for arguments in bad {
      let outcome = run(arguments)

      #expect(
        outcome.status == CommandExitStatus.usage.rawValue, "\(arguments) is a usage error")
      #expect(outcome.harness.host.checks.isEmpty, "\(arguments) checked nothing")
    }
  }

  @Test func test_agentCheck_needsTheStoreFolder_notJustASocket() {
    let file = TokenFileFixture()
    defer { file.remove() }
    let harness = CLIHarness()

    let status = harness.run([
      "--socket", "/tmp/x.sock", "--token-file", file.path, "agent", "check",
    ])

    #expect(status == CommandExitStatus.usage.rawValue, "a socket is not a store folder")
    #expect(harness.host.checks.isEmpty, "nothing was checked")
  }

  @Test func test_agentCheck_aMissingTokenFile_isATokenInputFailure() {
    let harness = CLIHarness()

    let status = harness.run([
      "--store", "/tmp/cl-store", "--token-file", "/nonexistent/token", "agent", "check",
    ])

    #expect(status == CommandExitStatus.tokenInput.rawValue, "the token cannot be read")
    #expect(harness.host.checks.isEmpty, "so nothing was checked")
  }

  // MARK: - Failures keep the class of what the service did

  @Test func test_aRefusalOfTheService_endsWithItsCodeAndItsClassStatus() throws {
    let host = FakeHost(
      result: .failure(AgentCheckError.serviceRefused(code: "agent_required", message: "m")))

    let outcome = run(["--json"], host: host)

    #expect(outcome.status == CommandExitStatus.permission.rawValue, "class permission, 5")
    #expect(outcome.harness.standardOutput.isEmpty, "nothing on standard output")
    #expect(
      outcome.harness.standardError.hasPrefix("{\"error\":{\"code\":\"agent_required\""),
      "the error document: \(outcome.harness.standardError)")
  }

  @Test func test_aServiceThatIsNotThere_isUnreachable() {
    let host = FakeHost(result: .failure(AgentCheckError.unreachable("no service")))

    let outcome = run(host: host)

    #expect(outcome.status == CommandExitStatus.unreachable.rawValue, "status 3")
    #expect(
      outcome.harness.standardError.contains("agent check failed"), "the text names the command")
  }

  // MARK: - The catalog

  @Test func test_agentCheck_isInTheCatalog_forAnAgent_withItsDocument() throws {
    let spec = try #require(
      CommandSpecs.all.first { $0.words == ["agent", "check"] }, "in the catalog")

    #expect(spec.audience == .agent, "an agent with its own token runs it")
    #expect(spec.document?.name == "agent check", "it prints a document")
    #expect(
      spec.options.map(\.name).sorted() == ["client", "home", "json", "store", "token-file"],
      "its own options")
    #expect(
      spec.options.first { $0.name == "store" }?.required == true, "the store is required")
  }

  @Test func test_agentCheck_help_touchesNothing() {
    let harness = CLIHarness()

    let status = harness.run(["agent", "check", "--help"])

    #expect(status == 0, "help exits 0")
    #expect(harness.host.checks.isEmpty, "and checks nothing")
    #expect(harness.standardOutput.contains("agent check"), "it describes the command")
  }
}
