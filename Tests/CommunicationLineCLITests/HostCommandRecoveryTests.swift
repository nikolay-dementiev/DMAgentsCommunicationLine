import CommunicationLineCLI
import CommunicationLineInstall
import Foundation
import Testing

/// The command as the owner runs it, in process: a temporary home and a recording launchd.
struct HostCommandRecoveryTests {
  @Test func test_ownerRecover_withAPlistThatStartsAnotherProgram_exits1_andChangesNothing() throws
  {
    let world = try HostWorld()
    let layout = HostLayout(home: URL(fileURLWithPath: world.home, isDirectory: true))
    for folder in [layout.storeFolder, layout.launchAgentsFolder] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    // The store refuses a folder that others can enter.
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o700], ofItemAtPath: layout.storeFolder.path)
    // All that recovery asks for before it looks at the plist is that something is installed.
    try Data().write(to: layout.manifestURL)
    try Data("the old token\n".utf8).write(to: layout.ownerTokenURL)
    try PropertyListSerialization.data(
      fromPropertyList: [
        "ProgramArguments": ["/tmp/clh-other/commline-service", layout.storeFolder.path]
      ], format: .xml, options: 0
    ).write(to: layout.plistURL)

    let status = world.run(["owner", "recover", "--home", world.home])

    #expect(status == CommandExitStatus.failure.rawValue, "the status of a failed host command")
    #expect(
      world.errors.contains(
        "owner recover failed: the plist \(layout.plistURL.path) starts program "
          + "/tmp/clh-other/commline-service"), "the refusal: \(world.errors)")
    #expect(world.launchd.calls.isEmpty, "nothing is asked of launchd: \(world.launchd.calls)")
    let tokenFile = try String(contentsOf: layout.ownerTokenURL, encoding: .utf8)
    #expect(tokenFile == "the old token\n", "the token file is left")
    #expect(
      !FileManager.default.fileExists(atPath: layout.databaseURL.path), "no database is created")
  }
}
