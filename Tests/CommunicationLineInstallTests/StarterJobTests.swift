import CommunicationLineInstall
import Foundation
import Testing

private func realUser() -> UInt32 { UInt32(geteuid()) }

/// A launchd that is asked to unload a job and keeps showing it.
private struct Stubborn: LaunchdControl {
  let real: any LaunchdControl

  func loadedJob(label: String, userID: UInt32) throws -> LoadedJob? {
    try real.loadedJob(label: label, userID: userID)
  }
  func bootstrap(plist: URL, userID: UInt32) throws {
    try real.bootstrap(plist: plist, userID: userID)
  }
  func bootout(label: String, userID: UInt32) throws {}
}

private struct JobWorld {
  let world: MailWorld

  init(program: Bool = true) throws {
    world = try MailWorld(userID: realUser())
    let layout = HostLayout(home: world.home.url)
    try FileManager.default.createDirectory(
      at: layout.binFolder, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o755])
    if program {
      FileManager.default.createFile(
        atPath: layout.starterBinary.path, contents: Data(),
        attributes: [.posixPermissions: 0o755])
    }
  }

  var layout: HostLayout { HostLayout(home: world.home.url) }
  var plist: URL {
    world.home.url.appendingPathComponent("Library/LaunchAgents/com.commline.starter.plist")
  }
  func job(_ launchd: (any LaunchdControl)? = nil) -> StarterJob {
    StarterJob(
      home: world.home.url, userID: realUser(), launchd: launchd ?? world.launchd, patience: 0.2)
  }
}

struct StarterJobTests {
  @Test func test_load_writesThePlistForTheStoreOfThisHomeAndLoadsIt() throws {
    let world = try JobWorld()

    try world.job().load()

    let object = try #require(
      PropertyListSerialization.propertyList(
        from: try Data(contentsOf: world.plist), format: nil) as? [String: Any], "a plist")
    #expect(object["Label"] as? String == "com.commline.starter", "the label")
    #expect(
      object["ProgramArguments"] as? [String]
        == [world.layout.starterBinary.path, "run", world.layout.storeFolder.path],
      "the program, the store of this home")
    #expect(object["KeepAlive"] as? Bool == true, "restarted after it replaces itself")
    #expect(object["ThrottleInterval"] as? Int == 60, "not in a tight loop")
    #expect(object["EnvironmentVariables"] == nil, "no environment, no token")
    #expect(try world.job().isLoaded(), "loaded")
  }

  @Test func test_load_withoutTheProgram_isRefusedAndChangesNothing() throws {
    let world = try JobWorld(program: false)

    #expect(throws: InstallError.self, "no program, no job") { try world.job().load() }

    #expect(!FileManager.default.fileExists(atPath: world.plist.path), "no plist")
    #expect(world.world.launchd.calls.isEmpty, "launchd was not asked")
  }

  @Test func test_unload_endsTheJobAndRemovesThePlist() throws {
    let world = try JobWorld()
    try world.job().load()

    try world.job().unload()

    #expect(try !world.job().isLoaded(), "gone")
    #expect(!FileManager.default.fileExists(atPath: world.plist.path), "no plist")
  }

  @Test func test_unload_whenTheJobStaysLoaded_saysSoAndKeepsThePlist() throws {
    let world = try JobWorld()
    try world.job().load()

    #expect(throws: InstallError.self, "it did not end") {
      try world.job(Stubborn(real: world.world.launchd)).unload()
    }

    #expect(FileManager.default.fileExists(atPath: world.plist.path), "the next run finds it")
  }

  @Test func test_unload_whenNothingWasEnabled_doesNothing() throws {
    let world = try JobWorld()

    try world.job().unload()

    #expect(world.world.launchd.calls.isEmpty, "nothing was unloaded")
  }

  @Test func test_loadAndUnload_aJobOfAnotherHome_areRefused() throws {
    let world = try JobWorld()
    world.world.launchd.holds(
      LoadedJob(plistPath: "/elsewhere/job.plist", programPath: "/elsewhere/commline-starter"))

    #expect(throws: InstallError.self, "not replaced") { try world.job().load() }
    #expect(throws: InstallError.self, "not stopped") { try world.job().unload() }

    #expect(world.world.launchd.calls.isEmpty, "the other job is left")
  }

  @Test func test_isLoaded_aJobOfTheSameNameThatIsNotThisHomes_isNot() throws {
    let world = try JobWorld()
    world.world.launchd.holds(
      LoadedJob(plistPath: "/tmp/elsewhere.plist", programPath: "/tmp/elsewhere"))

    #expect(try !world.job().isLoaded(), "enable must then try to load, and say why it cannot")
  }
}
