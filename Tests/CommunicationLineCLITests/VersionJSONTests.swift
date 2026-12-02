import CommunicationLineCLI
import Foundation
import Testing

/// `--version --json` is one document, and only for exactly those two arguments.
struct VersionJSONTests {
  private func textVersion() -> String {
    let harness = CLIHarness()
    _ = harness.run(["--version"])
    return String(harness.standardOutput.dropLast())
  }

  @Test(arguments: [["--version", "--json"], ["--json", "--version"]])
  func test_versionAndJSON_inEitherOrder_printTheVersionDocument(_ arguments: [String]) {
    let harness = CLIHarness()

    let status = harness.run(arguments)

    #expect(status == 0, "\(arguments) succeeds")
    #expect(
      harness.standardOutput == "{\"program_version\":\"\(textVersion())\",\"version\":1}\n",
      "\(arguments) prints the one document: \(harness.standardOutput)")
    #expect(harness.standardError.isEmpty, "nothing on standard error")
    #expect(harness.connectedSockets.isEmpty, "the service is not asked")
  }

  @Test func test_versionAlone_staysTheBareVersionString() {
    let harness = CLIHarness()

    let status = harness.run(["--version"])

    #expect(status == 0, "the text version succeeds")
    #expect(
      !harness.standardOutput.contains("{"), "no document without --json: \(harness.standardOutput)"
    )
    #expect(harness.standardOutput.hasSuffix("\n"), "one line")
  }

  /// Anything but exactly the two arguments is a usage error, and under `--json` a document.
  @Test(arguments: [
    ["--version", "--json", "--json"], ["--version", "--json", "x"], ["--version", "--json=1"],
    ["inbox", "--version", "--json"], ["--version", "inbox", "--json"],
  ])
  func test_anythingElse_isAUsageDocument_notTheVersion(_ arguments: [String]) {
    let harness = CLIHarness()

    let status = harness.run(arguments)

    #expect(status == CommandExitStatus.usage.rawValue, "\(arguments) is a usage error")
    #expect(harness.standardOutput.isEmpty, "\(arguments) prints nothing on standard output")
    #expect(
      harness.standardError.hasPrefix("{\"error\":{\"code\":\"usage\""),
      "\(arguments) is one usage document: \(harness.standardError)")
  }

  @Test func test_aDocumentThatCannotBeEncoded_isOneErrorDocument() {
    let harness = CLIHarness(encode: { _ in throw CocoaError(.coderInvalidValue) })

    let status = harness.run(["--version", "--json"])

    #expect(status == CommandExitStatus.failure.rawValue, "the version could not be printed")
    #expect(harness.standardOutput.isEmpty, "nothing on standard output")
    #expect(
      harness.standardError.hasPrefix("{\"error\":{\"code\":\"commline_failed\""),
      "one error document: \(harness.standardError)")
  }
}
