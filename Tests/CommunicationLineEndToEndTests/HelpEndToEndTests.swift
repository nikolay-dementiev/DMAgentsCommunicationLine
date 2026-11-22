import Foundation
import Testing

/// The built `commline` answers a help request with no store, no service and no token.
struct HelpEndToEndTests {
  @Test func test_theBuiltCommline_answersHelp_withoutAStoreOrAService() throws {
    let commline = try builtExecutable("commline")
    for arguments in [
      ["--help"], ["send", "--help"], ["family", "migrate", "-h"], ["help", "read"],
    ] {
      let child = try Child(commline, arguments)

      #expect(child.waitForExit(seconds: 10) == 0, "\(arguments) exits 0: \(child.standardError)")
      #expect(child.standardOutput.contains("commline"), "\(arguments) prints help")
      #expect(child.standardError.isEmpty, "\(arguments) prints nothing to stderr")
    }
  }

  @Test func test_theBuiltCommline_pointsAtHelp_afterAUsageError() throws {
    let child = try Child(try builtExecutable("commline"), ["send", "--bogus"])

    #expect(child.waitForExit(seconds: 10) == 2, "a usage error exits 2")
    #expect(
      child.standardError.hasSuffix("commline: see commline send --help\n"),
      "and points at the help: \(child.standardError)")
  }
}
