import Foundation
import Testing

/// The built `commline` answers a help request with no store, no service and no token, in a home
/// folder that is new and empty and with no other variable from the caller.
struct HelpEndToEndTests {
  private func emptyHome() throws -> URL {
    let home = URL(fileURLWithPath: "/tmp/clt-home-" + UUID().uuidString.prefix(8).lowercased())
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    return home
  }

  @Test func test_theBuiltCommline_answersHelp_inAnEmptyHome_andWritesNothing() async throws {
    let commline = try builtExecutable("commline")
    let home = try emptyHome()
    defer { try? FileManager.default.removeItem(at: home) }
    // No host command is among them: a defect that ran one here would act on the real account,
    // whose home folder does not follow HOME. `HostCommandHelpTests` covers their help.
    for arguments in [
      ["--help"], ["send", "--help"], ["help", "read"], ["principal", "--help"],
    ] {
      let child = try Child(commline, arguments, environment: ["HOME": home.path])

      #expect(
        await child.waitForExit(seconds: 10) == 0, "\(arguments) exits 0: \(child.standardError)")
      #expect(child.standardOutput.contains("commline"), "\(arguments) prints help")
      #expect(child.standardError.isEmpty, "\(arguments) prints nothing to stderr")
      let left = try FileManager.default.contentsOfDirectory(atPath: home.path)
      #expect(left.isEmpty, "\(arguments) leaves the home folder empty: \(left)")
    }
  }

  @Test func test_theBuiltCommline_pointsAtHelp_afterAUsageError() async throws {
    let home = try emptyHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let child = try Child(
      try builtExecutable("commline"), ["send", "--bogus"], environment: ["HOME": home.path])

    #expect(await child.waitForExit(seconds: 10) == 2, "a usage error exits 2")
    #expect(
      child.standardError.hasSuffix("commline: see commline send --help\n"),
      "and points at the help: \(child.standardError)")
  }

  @Test func test_theBuiltCommline_printsTheHelpDocument_inAnEmptyHome_andWritesNothing()
    async throws
  {
    let commline = try builtExecutable("commline")
    let home = try emptyHome()
    defer { try? FileManager.default.removeItem(at: home) }
    for arguments in [
      ["help", "--json"], ["--help", "--json"], ["send", "--help", "--json"],
      ["help", "setting", "--json"],
    ] {
      let child = try Child(commline, arguments, environment: ["HOME": home.path])

      #expect(
        await child.waitForExit(seconds: 10) == 0, "\(arguments) exits 0: \(child.standardError)")
      #expect(child.standardError.isEmpty, "\(arguments) prints nothing to stderr")
      let document = try #require(
        JSONSerialization.jsonObject(with: Data(child.standardOutput.utf8)) as? [String: Any],
        "\(arguments) prints one object: \(child.standardOutput)")
      #expect(document["version"] as? Int == 1, "\(arguments): the version")
      #expect(document["program"] as? String == "commline", "\(arguments): the program")
      #expect((document["commands"] as? [Any])?.isEmpty == false, "\(arguments): commands")
      let left = try FileManager.default.contentsOfDirectory(atPath: home.path)
      #expect(left.isEmpty, "\(arguments) leaves the home folder empty: \(left)")
    }
  }
}
