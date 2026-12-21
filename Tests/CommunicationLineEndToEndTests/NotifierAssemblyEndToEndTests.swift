import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// The real tools build and sign the bundle in a temporary home. The program inside it only draws
/// its icon here: it is never opened, so nothing is registered, asked or shown.
struct NotifierAssemblyEndToEndTests {
  @Test func test_theAssembledBundle_passesTheSystemChecks() throws {
    let release = ShortFolder()
    let home = ShortFolder()
    for folder in [release, home] {
      try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    }
    for name in MailLayout.programNames + ["commline-notifier"] {
      try FileManager.default.copyItem(
        at: try builtExecutable(name), to: release.url.appendingPathComponent(name))
    }

    let report = try Installer(
      layout: HostLayout(home: home.url), executableFolder: release.url, userID: 501,
      launchd: ProcessLaunchd(), readiness: TimedReadiness(),
      connect: { SocketServiceConnection(socketPath: $0) }
    ).installMailPrograms()

    let app = MailLayout(home: home.url).folder.appendingPathComponent("notifier/commline.app")
    #expect(report.notifier == .installed(app.path), "assembled: \(report.notifier)")
    let tools = ProcessRunner()
    let signature = try tools.run("/usr/bin/codesign", ["--verify", "--strict", app.path])
    #expect(signature.status == 0, "the signature holds: \(signature.output)")
    let plist = try tools.run(
      "/usr/bin/plutil", ["-lint", app.appendingPathComponent("Contents/Info.plist").path])
    #expect(plist.status == 0, "a property list: \(plist.output)")
    let icon = app.appendingPathComponent("Contents/Resources/commline.icns")
    #expect(try Data(contentsOf: icon).prefix(4) == Data("icns".utf8), "an icon file")
  }
}
