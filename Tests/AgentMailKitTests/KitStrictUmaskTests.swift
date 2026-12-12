import AgentMailTestSupport
import Foundation
import Testing

@Suite struct KitStrictUmaskTests {
  @Test(arguments: ["277", "400"])
  func theViewScriptsAreRunnableWhateverTheUmaskIs(umask: String) async throws {
    let family = try await RealFamily()
    let settings = try family.writeSettings()
    let program = try #require(BuiltProducts.program("mail-settings"), "mail-settings is built")
    let process = Process()
    // The mask of a test process is shared by every test, so only a child gets another one.
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [
      "-c", "umask \(umask); exec \"$0\" \"$@\"", program, "generate", "--settings-dir", settings,
    ]
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    let child = process

    try child.run()
    _ = await OffPool.blocking { Blocking.collect(child, out: out, err: err) }

    #expect(process.terminationStatus == 0, "generated")
    for name in ["alice", "bob"] {
      let path = "\(settings)/agents_settings_\(name).sh"
      let attributes = try FileManager.default.attributesOfItem(atPath: path)
      #expect(attributes[.posixPermissions] as? Int == 0o700, "mode of \(path)")
    }
  }
}
