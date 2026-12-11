import Foundation
import Testing

struct VersionEndToEndTests {
  @Test func test_bothProgramsPrintTheSameVersion() async throws {
    var printed: [String] = []
    for name in ["commline", "commline-service"] {
      let child = try Child(try builtExecutable(name), ["--version"])

      #expect(await child.waitForExit(seconds: 10) == 0, "\(name) --version exits 0")
      printed.append(child.standardOutput)
    }

    #expect(printed == ["0.1.0\n", "0.1.0\n"], "one version string, printed by both: \(printed)")
  }

  @Test func test_versionAsJSON_isOneDocumentInEitherOrder() async throws {
    for arguments in [["--version", "--json"], ["--json", "--version"]] {
      let child = try Child(try builtExecutable("commline"), arguments)

      #expect(await child.waitForExit(seconds: 10) == 0, "\(arguments) exits 0")
      #expect(
        child.standardOutput == "{\"program_version\":\"0.1.0\",\"version\":1}\n",
        "\(arguments) prints the one document: \(child.standardOutput)")
      #expect(child.standardError.isEmpty, "\(arguments) says nothing on standard error")
    }
  }
}
