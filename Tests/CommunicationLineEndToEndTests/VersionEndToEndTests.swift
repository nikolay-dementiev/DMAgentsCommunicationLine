import Foundation
import Testing

struct VersionEndToEndTests {
  @Test func test_theProgramsPrintTheSameVersion() async throws {
    var printed: [String] = []
    for name in ["commline", "commline-service", "commline-starter"] {
      let child = try Child(try builtExecutable(name), ["--version"])

      #expect(await child.waitForExit() == 0, "\(name) --version exits 0")
      printed.append(child.standardOutput)
    }

    #expect(printed == ["0.4.0\n", "0.4.0\n", "0.4.0\n"], "one version string for all: \(printed)")
  }

  @Test func test_versionAsJSON_isOneDocumentInEitherOrder() async throws {
    for arguments in [["--version", "--json"], ["--json", "--version"]] {
      let child = try Child(try builtExecutable("commline"), arguments)

      #expect(await child.waitForExit() == 0, "\(arguments) exits 0")
      #expect(
        child.standardOutput == "{\"program_version\":\"0.4.0\",\"version\":1}\n",
        "\(arguments) prints the one document: \(child.standardOutput)")
      #expect(child.standardError.isEmpty, "\(arguments) says nothing on standard error")
    }
  }
}
