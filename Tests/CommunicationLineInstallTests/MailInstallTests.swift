import CommunicationLineInstall
import CryptoKit
import Foundation
import Testing

/// A temporary home, the five mail programs next to "commline", and an installer on them.
struct MailWorld {
  /// What an install made by hand holds.
  static let handMadeNames = [
    "agent-mail", "mail-settings", "mail-flip", "mail-status", "mail-retire",
  ]
  static let names = handMadeNames + ["mail-hook", "mail-wake"]

  let home: TemporaryHome
  let executables: TemporaryHome
  let launchd = RecordingLaunchd()
  let installer: Installer

  var folder: URL {
    home.url.appendingPathComponent("Library/Application Support/agent-mail", isDirectory: true)
  }
  var bin: URL { folder.appendingPathComponent("bin", isDirectory: true) }
  var manifest: URL { folder.appendingPathComponent("commline-mail-manifest.json") }

  var uninstaller: Uninstaller {
    Uninstaller(
      layout: HostLayout(home: home.url), userID: 501, launchd: launchd,
      pendingMail: ScriptedPendingCount([0]))
  }

  init(
    userID: UInt32 = 501, files: any MailFiles = HostMailFiles(),
    tools: any CommandRunning = ProcessRunner()
  ) throws {
    home = try TemporaryHome()
    executables = try TemporaryHome()
    for name in Self.names + ["commline", "commline-agent", "commline-service", "commline-starter"]
    {
      try Data("new \(name)".utf8).write(to: executables.url.appendingPathComponent(name))
    }
    let service = FakeOwnerService()
    installer = Installer(
      layout: HostLayout(home: home.url), executableFolder: executables.url, userID: userID,
      launchd: launchd, readiness: AlwaysReady(), connect: { _ in service }, mailFiles: files,
      tools: tools)
  }

  /// Every entry under the home folder with its mode and contents, to show that nothing changed.
  func snapshot() throws -> [String: String] {
    var found: [String: String] = [:]
    let manager = FileManager.default
    for path in try manager.subpathsOfDirectory(atPath: home.url.path) {
      let url = home.url.appendingPathComponent(path)
      let attributes = try manager.attributesOfItem(atPath: url.path)
      let mode = String(attributes[.posixPermissions] as? Int ?? -1, radix: 8)
      switch attributes[.type] as? FileAttributeType {
      case .typeSymbolicLink:
        found[path] = "link " + (try manager.destinationOfSymbolicLink(atPath: url.path))
      case .typeDirectory: found[path] = "folder \(mode)"
      default:
        found[path] = "file \(mode) " + String(decoding: try Data(contentsOf: url), as: UTF8.self)
      }
    }
    return found
  }

  static func sha256(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }
}

struct MailOnlyInstallTests {
  @Test func test_mailOnly_placesTheFiveProgramsAndTheirManifestAndNothingElse() throws {
    let world = try MailWorld()

    let report = try world.installer.installMailPrograms()

    for name in MailWorld.names {
      let program = world.bin.appendingPathComponent(name)
      #expect(try Data(contentsOf: program) == Data("new \(name)".utf8), "\(name) is copied")
      #expect(try world.home.mode(of: program) == 0o755, "\(name) can be run")
    }
    #expect(try world.home.mode(of: world.folder) == 0o700, "the mail folder is private")
    #expect(try world.home.mode(of: world.bin) == 0o700, "so is its program folder")
    #expect(try world.home.mode(of: world.manifest) == 0o600, "and the manifest")
    #expect(!report.upgraded, "nothing was installed before")
    #expect(report.rollbackFolder == nil, "there was nothing to keep")
    let outside = try world.snapshot().keys.filter {
      !$0.hasPrefix("Library/Application Support/agent-mail") && $0 != "Library"
        && $0 != "Library/Application Support"
    }
    #expect(outside == [], "no store, token, launch agent or command file")
    #expect(world.launchd.calls.isEmpty, "launchd is not asked for anything")
  }

  @Test func test_theMailManifest_namesEachProgramWithItsHash() throws {
    let world = try MailWorld()

    _ = try world.installer.installMailPrograms()

    let document = try #require(
      try JSONSerialization.jsonObject(with: Data(contentsOf: world.manifest)) as? [String: Any])
    let programs = try #require(document["programs"] as? [[String: String]])
    #expect(programs.map { $0["name"] } == MailWorld.names, "the names, no path")
    #expect(
      programs.map { $0["sha256"] } == MailWorld.names.map { MailWorld.sha256("new \($0)") },
      "the hash of what was written")
    #expect(document["version"] as? Int == 1, "the format has a version")
    #expect(document["product_version"] is String, "the release that wrote it is named")
  }

  @Test func test_mailOnly_again_replacesTheProgramsAndKeepsTheFolderMode() throws {
    let world = try MailWorld()
    _ = try world.installer.installMailPrograms()
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: world.folder.path)
    try world.write("newer", to: world.executables.url.appendingPathComponent("agent-mail"))

    let report = try world.installer.installMailPrograms()

    #expect(report.upgraded, "an install of ours was there")
    #expect(
      try Data(contentsOf: world.bin.appendingPathComponent("agent-mail")) == Data("newer".utf8),
      "the program is replaced")
    #expect(try world.home.mode(of: world.folder) == 0o755, "a mode someone chose stays")
  }

  @Test func test_mailOnly_withAProgramMissing_writesNothing() throws {
    let world = try MailWorld()
    try FileManager.default.removeItem(
      at: world.executables.url.appendingPathComponent("mail-retire"))

    #expect(throws: InstallError.missingExecutable("mail-retire")) {
      _ = try world.installer.installMailPrograms()
    }
    #expect(try world.snapshot() == [:], "the home folder is untouched")
  }

  @Test func test_mailOnly_asRoot_isRefused() throws {
    let world = try MailWorld(userID: 0)

    #expect(throws: InstallError.refusedAsRoot) { _ = try world.installer.installMailPrograms() }
    #expect(try world.snapshot() == [:], "the home folder is untouched")
  }

  @Test(arguments: [
    "not json",
    #"{"version":1,"product_version":"1","programs":[{"name":"x","sha256":""}],"rollbacks":[]}"#,
    #"{"version":1,"product_version":"1","programs":[{"name":"../a","sha256":""}],"rollbacks":[]}"#,
    #"{"version":1,"product_version":"1","programs":[],"#
      + #""rollbacks":[{"folder":"rollback-/..","files":[]}]}"#,
    #"{"version":2,"product_version":"1","programs":[],"rollbacks":[]}"#,
  ])
  func test_aMailManifestThisInstallDidNotWrite_isRefused(contents: String) throws {
    let world = try MailWorld()
    try world.write(contents, to: world.manifest)
    let before = try world.snapshot()

    #expect(throws: InstallError.self) { _ = try world.installer.installMailPrograms() }
    #expect(try world.snapshot() == before, "nothing is written")
  }

  @Test(arguments: ["folder", "bin", "manifest", "program"])
  func test_aLinkWhereTheInstallWrites_isRefused(place: String) throws {
    let world = try MailWorld()
    _ = try world.installer.installMailPrograms()
    let target: URL =
      switch place {
      case "folder": world.folder
      case "bin": world.bin
      case "manifest": world.manifest
      default: world.bin.appendingPathComponent("mail-flip")
      }
    let moved = world.home.url.appendingPathComponent("elsewhere")
    try FileManager.default.moveItem(at: target, to: moved)
    try FileManager.default.createSymbolicLink(at: target, withDestinationURL: moved)
    let before = try world.snapshot()

    #expect(throws: InstallError.self) { _ = try world.installer.installMailPrograms() }
    #expect(try world.snapshot() == before, "nothing is written through or over the link")
  }
}

struct FullInstallMailTests {
  @Test func test_install_placesEightProgramsAndBothManifests() throws {
    let world = try MailWorld()

    let report = try world.installer.install()

    let commline = HostLayout(home: world.home.url)
    for program in MailWorld.names.map({ world.bin.appendingPathComponent($0) })
      + [commline.clientBinary, commline.serviceBinary]
    {
      #expect(FileManager.default.fileExists(atPath: program.path), "\(program.lastPathComponent)")
    }
    #expect(FileManager.default.fileExists(atPath: commline.manifestURL.path), "commline's own")
    #expect(FileManager.default.fileExists(atPath: world.manifest.path), "the mail one")
    #expect(report.mail?.programsFolder == world.bin.path, "the report names the mail programs")
  }

  @Test func test_install_byTheInstalledCommline_repairsTheServiceAndLeavesTheMailPrograms()
    throws
  {
    let world = try MailWorld()
    _ = try world.installer.install()
    let mail = try world.snapshot().filter { $0.key.contains("agent-mail") }
    let layout = HostLayout(home: world.home.url)
    let service = FakeOwnerService()

    let report = try Installer(
      layout: layout, executableFolder: layout.binFolder, userID: 501, launchd: world.launchd,
      readiness: AlwaysReady(), connect: { _ in service }
    ).install()

    #expect(report.mail == nil, "there is nothing next to the installed commline to place")
    #expect(try world.snapshot().filter { $0.key.contains("agent-mail") } == mail, "they stay")
  }

  @Test func test_install_withAMailProgramMissing_writesNothingAndAsksLaunchdNothing() throws {
    let world = try MailWorld()
    try FileManager.default.removeItem(
      at: world.executables.url.appendingPathComponent("mail-status"))

    #expect(throws: InstallError.missingExecutable("mail-status")) {
      _ = try world.installer.install()
    }
    #expect(try world.snapshot() == [:], "the home folder is untouched")
    #expect(world.launchd.calls.isEmpty, "the service is not touched")
  }

  @Test func test_install_overProgramsItDidNotInstall_isRefusedBeforeTheServiceIsStopped() throws {
    let world = try MailWorld()
    try world.write("someone else's", to: world.bin.appendingPathComponent("agent-mail"))
    let commline = HostLayout(home: world.home.url)
    world.launchd.holds(
      LoadedJob(plistPath: commline.plistURL.path, programPath: commline.serviceBinary.path))
    let before = try world.snapshot()

    #expect(throws: InstallError.self) { _ = try world.installer.install() }
    #expect(try world.snapshot() == before, "nothing is written")
    #expect(world.launchd.loaded, "the service of this home stays loaded")
  }
}

struct MailUninstallTests {
  private func uninstall(_ world: MailWorld, deleteData: Bool = false) throws -> UninstallReport {
    try Uninstaller(
      layout: HostLayout(home: world.home.url), userID: 501, launchd: world.launchd,
      pendingMail: StorePendingMailCounter()
    ).uninstall(deleteData: deleteData)
  }

  /// Files of the mail system and a kept rollback folder, which uninstall must leave alone.
  private func addData(_ world: MailWorld) throws -> [String: String] {
    try world.write("mail", to: world.folder.appendingPathComponent("state/alice/ledger.jsonl"))
    try world.write("old", to: world.folder.appendingPathComponent("rollback-1/agent-mail"))
    try world.write("x", to: world.home.url.appendingPathComponent(".config/agent-mail/x.json"))
    return try world.snapshot().filter { Self.isData($0.key) }
  }

  private static func isData(_ path: String) -> Bool {
    path.contains("state/") || path.contains("rollback-") || path.contains(".config/")
  }

  @Test func test_uninstall_afterAFullInstall_removesTheProgramsAndKeepsTheMailData() throws {
    let world = try MailWorld()
    _ = try world.installer.install()
    let data = try addData(world)

    let report = try uninstall(world)

    #expect(!FileManager.default.fileExists(atPath: world.bin.path), "no mail program is left")
    #expect(!FileManager.default.fileExists(atPath: world.manifest.path), "nor the mail manifest")
    #expect(try world.snapshot().filter { Self.isData($0.key) } == data, "mail data is identical")
    #expect(report.removed.contains(world.manifest.path), "the report names what went")
  }

  @Test func test_uninstall_afterAMailOnlyInstall_removesOnlyTheMailProgramsWithoutLaunchd() throws
  {
    let world = try MailWorld()
    _ = try world.installer.installMailPrograms()
    let data = try addData(world)

    let report = try uninstall(world)

    #expect(!FileManager.default.fileExists(atPath: world.bin.path), "no mail program is left")
    #expect(!FileManager.default.fileExists(atPath: world.manifest.path), "nor the mail manifest")
    #expect(try world.snapshot().filter { Self.isData($0.key) } == data, "mail data is identical")
    #expect(world.launchd.calls.isEmpty, "there is no service to stop")
    #expect(report.storeFolder == nil, "there is no store")
  }

  @Test func test_uninstall_namesTheRollbackFoldersItKeeps() throws {
    let world = try MailWorld()
    _ = try world.installer.installMailPrograms()
    _ = try addData(world)
    var document = try #require(
      try JSONSerialization.jsonObject(with: Data(contentsOf: world.manifest)) as? [String: Any])
    document["rollbacks"] = [["folder": "rollback-1", "files": []]]
    try JSONSerialization.data(withJSONObject: document).write(to: world.manifest)

    let report = try uninstall(world)

    #expect(
      report.mailRollbacks == [world.folder.appendingPathComponent("rollback-1").path],
      "the kept folder is named")
  }

  @Test func test_uninstall_deleteData_onAMailOnlyInstall_isRefused() throws {
    let world = try MailWorld()
    _ = try world.installer.installMailPrograms()
    let before = try world.snapshot()

    let error = #expect(throws: UninstallError.noStore) {
      _ = try uninstall(world, deleteData: true)
    }
    let message = "\(try #require(error))"
    #expect(message.contains("a store kept by an earlier uninstall"), "not \"no data\": \(message)")
    #expect(try world.snapshot() == before, "nothing is removed")
  }

  @Test(arguments: ["foreign name", "link"])
  func test_uninstall_withAMailManifestItCannotTrust_removesNothing(fault: String) throws {
    let world = try MailWorld()
    _ = try world.installer.install()
    if fault == "link" {
      let program = world.bin.appendingPathComponent("mail-flip")
      try FileManager.default.removeItem(at: program)
      try FileManager.default.createSymbolicLink(
        at: program, withDestinationURL: world.home.url.appendingPathComponent("elsewhere"))
    } else {
      try world.write(
        #"{"version":1,"product_version":"1","programs":[{"name":"x","sha256":""}],"#
          + #""rollbacks":[]}"#, to: world.manifest)
    }
    let before = try world.snapshot()
    let calls = world.launchd.calls

    #expect(throws: UninstallError.self) { _ = try uninstall(world) }
    #expect(try world.snapshot() == before, "nothing is removed")
    #expect(world.launchd.calls == calls, "the service is not touched")
  }

  @Test func test_uninstall_leavesProgramsItDidNotInstall() throws {
    let world = try MailWorld()
    _ = try world.installer.install()
    try FileManager.default.removeItem(at: world.manifest)
    let mail = try world.snapshot().filter { $0.key.contains("agent-mail") }

    _ = try uninstall(world)

    #expect(try world.snapshot().filter { $0.key.contains("agent-mail") } == mail, "they stay")
  }

  @Test func test_uninstall_withNothingInstalled_saysSo() throws {
    let world = try MailWorld()

    #expect(throws: UninstallError.notInstalled) { _ = try uninstall(world) }
  }
}

struct UnlistedProgramTests {
  private func expectRefused(_ world: MailWorld) throws {
    let before = try world.snapshot()

    #expect(throws: InstallError.self) { try world.installer.installMailPrograms() }

    #expect(try world.snapshot() == before, "nothing changed")
  }

  @Test func test_aMailHookThatNoInstallPlaced_isNotOverwritten() throws {
    let world = try MailWorld()
    try world.write("somebody's own", to: world.bin.appendingPathComponent("mail-hook"))

    try expectRefused(world)
  }

  @Test func test_anUpgradeOverAManifestOfFive_refusesAMailHookItDoesNotList() throws {
    let world = try MailWorld()
    _ = try world.installer.installMailPrograms()
    let listed = try JSONSerialization.jsonObject(with: Data(contentsOf: world.manifest))
    var document = try #require(listed as? [String: Any])
    let programs = try #require(document["programs"] as? [[String: String]])
    document["programs"] = programs.filter { $0["name"] != "mail-hook" }
    try JSONSerialization.data(withJSONObject: document).write(to: world.manifest)

    try expectRefused(world)
    try FileManager.default.removeItem(at: world.bin.appendingPathComponent("mail-hook"))
    #expect(try world.installer.installMailPrograms().upgraded, "five become six")
  }
}
