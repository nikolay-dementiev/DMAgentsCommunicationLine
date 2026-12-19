import CommunicationLineInstall
import Foundation
import Testing

private func realUser() -> UInt32 { UInt32(geteuid()) }

private struct JobWorld {
  let world: MailWorld

  init() throws {
    world = try MailWorld(userID: realUser())
    _ = try world.installer.installMailPrograms()
  }

  var job: MailWakeJob {
    MailWakeJob(home: world.home.url, userID: realUser(), launchd: world.launchd)
  }
  var plist: URL {
    world.home.url.appendingPathComponent("Library/LaunchAgents/com.commline.mail-wake.plist")
  }
}

struct MailWakeJobTests {
  @Test func test_enable_writesTheOnePlistAndLoadsIt() throws {
    let world = try JobWorld()

    let lines = try world.job.enable()

    let data = try Data(contentsOf: world.plist)
    let object = try #require(
      PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], "a plist")
    #expect(object["Label"] as? String == "com.commline.mail-wake", "the label")
    #expect(
      object["ProgramArguments"] as? [String]
        == [world.world.bin.appendingPathComponent("mail-wake").path, "run"], "the program, run")
    #expect(object["RunAtLoad"] as? Bool == true, "started at login")
    #expect(object["KeepAlive"] as? Bool == true, "restarted after it replaces itself")
    #expect(object["EnvironmentVariables"] == nil, "no environment, no token")
    let mode = try FileManager.default.attributesOfItem(atPath: world.plist.path)[.posixPermissions]
    #expect(mode as? Int == 0o644, "readable, not writable by others")
    #expect(world.world.launchd.loaded, "the job is loaded")
    #expect(lines.first == "mail-wake enabled", "and it says so: \(lines)")
  }

  @Test func test_enableTwice_replacesTheLoadedJobAndKeepsOne() throws {
    let world = try JobWorld()
    _ = try world.job.enable()

    _ = try world.job.enable()

    let calls = world.world.launchd.calls.map { $0.split(separator: " ").first.map(String.init) }
    #expect(calls == ["bootstrap", "bootout", "bootstrap"], "unloaded before it is loaded again")
  }

  @Test func test_enable_withoutTheProgram_isRefusedAndChangesNothing() throws {
    let world = try JobWorld()
    try FileManager.default.removeItem(at: world.world.bin.appendingPathComponent("mail-wake"))

    #expect(throws: InstallError.self, "no program, no job") { try world.job.enable() }

    #expect(!FileManager.default.fileExists(atPath: world.plist.path), "no plist")
    #expect(world.world.launchd.calls.isEmpty, "launchd was not asked")
  }

  @Test func test_enable_whenThePlistCannotBeWritten_theOldJobKeepsRunning() throws {
    let world = try JobWorld()
    _ = try world.job.enable()
    let folder = world.plist.deletingLastPathComponent().path
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
    }

    #expect(throws: InstallError.self, "the write fails") { try world.job.enable() }

    #expect(world.world.launchd.loaded, "the job that ran is still loaded")
    let calls = world.world.launchd.calls.map { $0.split(separator: " ").first.map(String.init) }
    #expect(calls == ["bootstrap"], "nothing was stopped before the write: \(calls)")
  }

  @Test func test_enable_aLinkWhereThePlistGoes_isRefused() throws {
    let world = try JobWorld()
    let folder = world.plist.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: world.plist.path, withDestinationPath: "/tmp/elsewhere")

    #expect(throws: InstallError.self, "a link is not written through") { try world.job.enable() }

    #expect(world.world.launchd.calls.isEmpty, "nothing was loaded")
  }

  @Test func test_enable_whenAnotherJobHoldsTheLabel_leavesItAlone() throws {
    let world = try JobWorld()
    world.world.launchd.holds(LoadedJob(plistPath: "/elsewhere.plist", programPath: "/elsewhere"))

    #expect(throws: InstallError.self, "not ours") { try world.job.enable() }

    #expect(world.world.launchd.calls.isEmpty, "no bootout of somebody else's job")
    #expect(!FileManager.default.fileExists(atPath: world.plist.path), "no plist written")
  }

  @Test func test_enable_whenAnotherProgramsPlistIsThere_isRefusedAndLeavesIt() throws {
    let world = try JobWorld()
    try FileManager.default.createDirectory(
      at: world.plist.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("<plist>another program</plist>".utf8).write(to: world.plist)

    #expect(throws: InstallError.self, "a plist that is not ours is not replaced") {
      try world.job.enable()
    }

    #expect(
      (try? String(contentsOf: world.plist, encoding: .utf8)) == "<plist>another program</plist>",
      "the file is as it was")
    #expect(!world.world.launchd.loaded, "and nothing was loaded")
  }

  @Test func test_disable_unloadsAndRemovesWhatIsOurs_andKeepsWhatIsNot() throws {
    let world = try JobWorld()
    _ = try world.job.enable()

    let lines = try world.job.disable()

    #expect(!world.world.launchd.loaded, "unloaded")
    #expect(!FileManager.default.fileExists(atPath: world.plist.path), "plist removed")
    #expect(lines.contains("mail-wake stopped"), "said: \(lines)")

    try Data("not ours".utf8).write(to: world.plist)
    #expect(throws: InstallError.self, "a foreign file stays") { try world.job.disable() }
    #expect(FileManager.default.fileExists(atPath: world.plist.path), "left where it was")
  }

  @Test func test_disable_whenNothingWasEnabled_saysSo() throws {
    let world = try JobWorld()

    #expect(try world.job.disable() == ["mail-wake was not enabled"], "a plain answer")
  }

  @Test func test_uninstall_refusesToRemoveTheProgramWhenTheLoginItemCannotBeSwitchedOff() throws {
    let world = try JobWorld()
    _ = try world.job.enable()
    world.world.launchd.failsToAnswer(.launchd("launchd does not answer"))
    let uninstaller = Uninstaller(
      layout: HostLayout(home: world.world.home.url), userID: realUser(),
      launchd: world.world.launchd, pendingMail: StorePendingMailCounter())

    #expect(throws: UninstallError.self, "refused") { try uninstaller.uninstall(deleteData: false) }

    #expect(
      FileManager.default.fileExists(
        atPath: world.world.bin.appendingPathComponent("mail-wake").path),
      "the program stays under its login item")
  }

  @Test func test_uninstall_switchesTheLoginItemOffFirst() throws {
    let world = try JobWorld()
    _ = try world.job.enable()
    let uninstaller = Uninstaller(
      layout: HostLayout(home: world.world.home.url), userID: realUser(),
      launchd: world.world.launchd, pendingMail: StorePendingMailCounter())

    _ = try uninstaller.uninstall(deleteData: false)

    #expect(!world.world.launchd.loaded, "unloaded")
    #expect(!FileManager.default.fileExists(atPath: world.plist.path), "plist gone")
    #expect(
      !FileManager.default.fileExists(
        atPath: world.world.bin.appendingPathComponent("mail-wake").path),
      "program gone")
  }
}

struct MailWakeUninstallOrderTests {
  @Test func test_uninstallDeleteData_onAMailOnlyInstall_isRefusedBeforeTheLoginItemIsTouched()
    throws
  {
    let world = try JobWorld()
    _ = try world.job.enable()
    let uninstaller = Uninstaller(
      layout: HostLayout(home: world.world.home.url), userID: realUser(),
      launchd: world.world.launchd, pendingMail: StorePendingMailCounter())

    #expect(throws: UninstallError.self, "no store to delete") {
      try uninstaller.uninstall(deleteData: true)
    }

    #expect(world.world.launchd.loaded, "the login item still runs: nothing was uninstalled")
    #expect(FileManager.default.fileExists(atPath: world.plist.path), "and its plist stays")
  }
}
