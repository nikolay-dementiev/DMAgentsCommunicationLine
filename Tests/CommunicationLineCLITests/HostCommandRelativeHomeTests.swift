import CommunicationLineCLI
import Testing

/// A relative `--home` would be read against the folder the command happens to run in, and `~` is
/// not expanded by the program. The tests use a recording host, so a command that gets through
/// touches nothing.
struct HostCommandRelativeHomeTests {
  private struct Command: Sendable, CustomTestStringConvertible {
    let words: [String]
    let options: [String]
    var needsToken = false

    var testDescription: String { words.joined(separator: " ") }
  }

  private static let commands = [
    Command(words: ["install"], options: []),
    Command(words: ["uninstall"], options: ["--delete-data"]),
    Command(words: ["owner", "recover"], options: []),
    Command(
      words: ["agent", "add"], options: ["--family", "f", "--role", "agent", "--name", "a"],
      needsToken: true),
    Command(words: ["family", "migrate"], options: ["--plan", "/p.json"], needsToken: true),
  ]

  private func run(_ command: Command, home: [String]) -> (status: Int32, harness: CLIHarness) {
    let file = TokenFileFixture()
    defer { file.remove() }
    let owner = command.needsToken ? ["--store", "/s", "--token-file", file.path] : []
    let harness = CLIHarness()
    let status = harness.run(owner + command.words + command.options + home)
    return (status, harness)
  }

  private func hostCalls(_ host: FakeHost) -> Int {
    host.installs.count + host.uninstalls.count + host.recoveries.count + host.agents.count
      + host.migrations.count
  }

  @Test(arguments: commands.indices)
  func test_aHomeThatIsNotAbsolute_isAUsageError_andTheHostIsNotCalled(_ index: Int) {
    let command = Self.commands[index]
    for home in [
      ["--home", "rel"], ["--home", "./x"], ["--home", "../x"], ["--home", "--json"],
      ["--home=rel"], ["--home=~/x"], ["--home", "~/x"], ["--home", "/h", "--home", "rel"],
      ["--home", "rel", "--home", "/h"],
    ] {
      let outcome = run(command, home: home)

      let name = "\(command.testDescription) \(home)"
      #expect(outcome.status == CommandExitStatus.usage.rawValue, "\(name) is a usage error")
      #expect(hostCalls(outcome.harness.host) == 0, "\(name) reaches no host command")
      #expect(
        outcome.harness.standardError.hasPrefix("commline: --home must be an absolute path\n"),
        "\(name) says why: \(outcome.harness.standardError)")
      #expect(outcome.harness.standardOutput.isEmpty, "\(name) prints no result")
    }
  }

  /// Without this the test above could pass because the rest of the command line was wrong.
  @Test(arguments: commands.indices)
  func test_anAbsoluteHome_reachesTheHost(_ index: Int) {
    let command = Self.commands[index]

    let outcome = run(command, home: ["--home", "/h"])

    #expect(
      outcome.status == 0,
      "\(command.testDescription) runs: \(outcome.harness.standardError)")
    #expect(
      hostCalls(outcome.harness.host) == 1, "\(command.testDescription) reaches the host")
  }
}
