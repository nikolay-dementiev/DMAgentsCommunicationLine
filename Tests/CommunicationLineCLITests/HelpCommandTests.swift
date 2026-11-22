import CommunicationLineCLI
import CommunicationLineDomain
import Foundation
import Testing

/// `--help`, `-h` and `help` print what the catalog declares and do nothing else: no connection,
/// no token read, no host call.
struct HelpCommandTests {
  private let broken = ["--token-file", "/nonexistent/token"]

  private func helpOf(_ arguments: [String]) -> (status: Int32, harness: CLIHarness) {
    let harness = CLIHarness()
    return (harness.run(arguments), harness)
  }

  private func untouched(_ harness: CLIHarness, _ what: String) {
    #expect(harness.connectedSockets.isEmpty, "\(what) connects to nothing")
    #expect(harness.connection.requests.isEmpty, "\(what) sends nothing")
    #expect(
      harness.host.installs.isEmpty && harness.host.uninstalls.isEmpty
        && harness.host.agents.isEmpty && harness.host.migrations.isEmpty
        && harness.host.recoveries.isEmpty,
      "\(what) makes no host call")
  }

  @Test func test_help_ofEveryCommand_listsItsOptionsAndPositionals_andTouchesNothing() {
    for spec in CommandSpecs.all {
      let (status, harness) = helpOf(spec.words + ["--help"] + broken)

      #expect(status == 0, "\(spec.words) --help exits 0: \(harness.standardError)")
      #expect(harness.standardError.isEmpty, "\(spec.words) --help writes nothing to stderr")
      #expect(
        harness.standardOutput.contains(spec.usageLine),
        "\(spec.words) --help shows the usage line \(spec.usageLine)")
      #expect(
        harness.standardOutput.contains(spec.summary), "\(spec.words) --help shows the summary")
      for option in spec.acceptedOptions {
        #expect(
          harness.standardOutput.contains("--\(option.name)"),
          "\(spec.words) --help lists --\(option.name)")
      }
      for positional in spec.positionals {
        #expect(
          harness.standardOutput.contains("<\(positional.name)>"),
          "\(spec.words) --help lists <\(positional.name)>")
      }
      untouched(harness, "\(spec.words) --help")
    }
  }

  @Test func test_dashH_andTheHelpWord_answerLikeDashDashHelp() {
    for spec in CommandSpecs.all {
      let long = helpOf(spec.words + ["--help"]).harness.standardOutput
      let short = helpOf(spec.words + ["-h"])
      let word = helpOf(["help"] + spec.words)

      #expect(short.harness.standardOutput == long, "\(spec.words) -h is --help")
      #expect(word.harness.standardOutput == long, "help \(spec.words) is --help")
      #expect(short.status == 0 && word.status == 0, "\(spec.words) both exit 0")
    }
  }

  @Test func test_aGroupOfWords_listsTheCommandsUnderIt() {
    let (status, harness) = helpOf(["principal", "--help"])

    #expect(status == 0, "a group is a help request too")
    for verb in ["create", "list", "disable", "enable"] {
      #expect(
        harness.standardOutput.contains("principal \(verb)"), "principal \(verb) is listed")
    }
  }

  @Test func test_help_winsOverABrokenCommandLine_butNotOverAValue() throws {
    let bogus = helpOf(["send", "--bogus", "--help"])
    #expect(
      bogus.status == 0, "an unknown option does not stop the help: \(bogus.harness.standardError)")
    #expect(bogus.harness.standardOutput.contains("commline send"), "it is the help of send")

    let file = TokenFileFixture()
    defer { file.remove() }
    let harness = CLIHarness()
    let status = harness.run([
      "--store", "/tmp/cl-store", "--token-file", file.path, "send", "--to", "p1", "--subject", "s",
      "--body", "--help",
    ])
    #expect(status == 0, "a value that looks like --help is a value: \(harness.standardError)")
    #expect(
      harness.connection.requests.first?.arguments["body"] == .string("--help"),
      "the body is --help")
    #expect(harness.standardOutput.contains("commline send ") == false, "and no help is printed")

    let without = helpOf(["send", "--bogus"])
    #expect(without.status == CommandExitStatus.usage.rawValue, "without help it is still exit 2")
  }

  @Test func test_theWholeTree_listsEveryCommandAndEveryExitStatus() {
    for arguments in [["--help"], ["-h"], ["help"]] {
      let (status, harness) = helpOf(arguments)

      #expect(status == 0, "\(arguments) exits 0")
      untouched(harness, "\(arguments)")
      for spec in CommandSpecs.all {
        #expect(
          harness.standardOutput.contains("commline " + spec.words.joined(separator: " ")),
          "\(arguments) lists \(spec.words)")
        #expect(harness.standardOutput.contains(spec.summary), "and its summary")
      }
      for exit in CommandExitStatus.allCases {
        #expect(
          harness.standardOutput.contains("\(exit.rawValue)  "),
          "\(arguments) lists the exit status \(exit.rawValue)")
      }
      for option in CommandSpecs.globalOptions {
        #expect(harness.standardOutput.contains("--\(option.name)"), "and --\(option.name)")
      }
      #expect(harness.standardOutput.contains("docs/cli.md"), "and points at docs/cli.md")
    }
  }

  @Test func test_help_ofWordsThatNameNoCommand_isAUsageError_withAPointer() {
    let (status, harness) = helpOf(["help", "nosuch"])

    #expect(status == CommandExitStatus.usage.rawValue, "exit 2")
    #expect(harness.standardOutput.isEmpty, "nothing on stdout")
    #expect(harness.standardError.contains("nosuch"), "it names the words")
    #expect(
      harness.standardError.hasSuffix("commline: see commline --help\n"), "and points at the tree")
  }

  @Test func test_everyUsageError_endsWithAPointerToTheHelpOfTheCommand() {
    let cases: [([String], String)] = [
      (["send", "--bogus"], "commline: see commline send --help\n"),
      (["read"], "commline: see commline read --help\n"),
      (
        ["principal", "create", "--store", "/s"], "commline: see commline principal create --help\n"
      ),
      (["install", "--delete-data"], "commline: see commline install --help\n"),
      (["nosuch"], "commline: see commline --help\n"),
      ([], "commline: see commline --help\n"),
      (["help", "send", "nonsense"], "commline: see commline --help\n"),
    ]
    for (arguments, last) in cases {
      let (status, harness) = helpOf(arguments)

      #expect(status == CommandExitStatus.usage.rawValue, "\(arguments) is a usage error")
      #expect(
        harness.standardError.hasSuffix(last),
        "\(arguments) ends with the pointer: \(harness.standardError)")
    }
  }

  @Test func test_version_isUnchanged() {
    let (status, harness) = helpOf(["--version"])

    #expect(status == 0, "exit 0")
    #expect(harness.standardOutput == ProductVersion.current + "\n", "only the version")
  }

  @Test func test_aTokenGivenAsAnArgument_isRefused_evenWithHelp_andIsNeverEchoed() {
    for arguments in [
      ["--token", "S3CR3T", "--help"], ["help", "--token", "S3CR3T"], ["--token=S3CR3T", "--help"],
    ] {
      let (status, harness) = helpOf(arguments)

      #expect(status == CommandExitStatus.usage.rawValue, "\(arguments) is a usage error")
      #expect(!harness.standardError.contains("S3CR3T"), "\(arguments) never echoes the token")
      #expect(
        harness.standardError.contains("a token is never taken from an argument"),
        "\(arguments) says why: \(harness.standardError)")
      #expect(harness.standardOutput.isEmpty, "\(arguments) prints no help")
    }
  }
}
