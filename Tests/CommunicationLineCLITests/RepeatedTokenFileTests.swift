import CommunicationLineCLI
import Testing

/// A second `--token-file` would quietly replace the one the caller, or a rule that allows the
/// command by its first words, has fixed.
struct RepeatedTokenFileTests {
  @Test func test_aSecondTokenFile_isRefusedAndNothingIsSent() {
    let own = TokenFileFixture(token: "tok-own-0123456789")
    let other = TokenFileFixture(token: "tok-other-0123456789")
    defer {
      own.remove()
      other.remove()
    }
    for arguments in [
      ["--token-file", own.path, "inbox", "--token-file", other.path],
      ["--token-file=" + own.path, "--token-file=" + other.path, "inbox"],
    ] {
      let harness = CLIHarness()

      let status = harness.run(["--store", "/tmp/cl-store"] + arguments)

      #expect(status == CommandExitStatus.usage.rawValue, "\(arguments) is a usage error")
      #expect(harness.connection.requests.isEmpty, "\(arguments) sent nothing")
      #expect(harness.standardError.contains("--token-file"), "the message names the option")
    }
  }
}
