import AgentMailCLI
import AgentMailDomain
import Foundation
import Testing

struct HelpTests {
  private func run(_ arguments: [String]) async -> RunResult {
    await AgentMailApp(environment: [:], readStdin: { Data() }).run(arguments: arguments)
  }

  @Test(arguments: [["--help"], ["-h"]])
  func test_help_printsTheUsageAndExitsZero(arguments: [String]) async {
    let result = await run(arguments)

    #expect(result.status == 0, "a help request is not an error: \(result.rendered.stderr)")
    #expect(result.rendered.stderr.isEmpty, "nothing goes to standard error")
    for word in ["--as", "--json", "status", "send", "inbox", "read", "ack", "resend", "wait"] {
      #expect(result.rendered.stdout.contains(word), "the usage names \(word)")
    }
  }

  @Test func test_version_printsTheReleaseAndExitsZero() async {
    let result = await run(["--version"])

    #expect(result.status == 0, "asking the version is not an error: \(result.rendered.stderr)")
    #expect(result.rendered.stdout == AgentMailVersion.current + "\n", "the version and no more")
    #expect(result.rendered.stderr.isEmpty, "nothing goes to standard error")
  }
}
