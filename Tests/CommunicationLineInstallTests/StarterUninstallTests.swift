import CommunicationLineInstall
import Darwin
import Foundation
import Testing

private func realUser() -> UInt32 { UInt32(geteuid()) }

/// A launchd that keeps one job per label, so that the starter and the service are told apart.
final class LabelledLaunchd: LaunchdControl, @unchecked Sendable {
  private let lock = NSLock()
  private var jobs: [String: LoadedJob] = [:]
  private var ended: [String] = []
  private var begun: [String] = []
  var staying: Set<String> = []
  var refusing: Set<String> = []

  var bootouts: [String] { lock.withLock { ended } }
  var bootstraps: [String] { lock.withLock { begun } }

  func loadedJob(label: String, userID: UInt32) throws -> LoadedJob? {
    lock.withLock { jobs[label] }
  }

  func bootstrap(plist: URL, userID: UInt32) throws {
    let job = try LoadedJob(plist: plist)
    let label = plist.deletingPathExtension().lastPathComponent
    if refusing.contains(label) { throw InstallError.launchd("refused") }
    lock.withLock {
      begun.append(label)
      jobs[label] = job
    }
  }

  func bootout(label: String, userID: UInt32) throws {
    lock.withLock {
      ended.append(label)
      if !staying.contains(label) { jobs[label] = nil }
    }
  }
}

private struct World {
  let home: TemporaryHome
  let layout: HostLayout
  let jobs = LabelledLaunchd()

  init() throws {
    home = try TemporaryHome()
    let executables = try TemporaryHome()
    layout = HostLayout(home: home.url)
    for name in ["commline", "commline-agent", "commline-service", "commline-starter"] {
      FileManager.default.createFile(
        atPath: executables.url.appendingPathComponent(name).path,
        contents: Data("binary \(name)".utf8))
    }
    try writeFakeMailPrograms(in: executables.url)
    let service = FakeOwnerService()
    _ = try Installer(
      layout: layout, executableFolder: executables.url, userID: realUser(),
      launchd: RecordingLaunchd(), readiness: AlwaysReady(), connect: { _ in service }
    ).install()
    try jobs.bootstrap(plist: layout.plistURL, userID: realUser())
    try starter.load()
    try FileManager.default.createDirectory(
      at: startFolder, withIntermediateDirectories: true)
    FileManager.default.createFile(
      atPath: startFolder.appendingPathComponent("consent.json").path, contents: Data("{}".utf8))
  }

  var starter: StarterJob {
    StarterJob(home: home.url, userID: realUser(), launchd: jobs, patience: 0.2)
  }
  var startFolder: URL { layout.storeFolder.appendingPathComponent("start") }
  var plist: URL {
    layout.launchAgentsFolder.appendingPathComponent("\(StarterJob.label).plist")
  }
  var uninstaller: Uninstaller {
    Uninstaller(
      layout: layout, userID: realUser(), launchd: jobs, pendingMail: ScriptedPendingCount([0]))
  }

  func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

  var untouched: Bool {
    exists(layout.clientBinary) && exists(layout.starterBinary) && exists(layout.manifestURL)
      && exists(startFolder.appendingPathComponent("consent.json"))
  }
}

struct StarterUninstallTests {
  @Test(arguments: [false, true])
  func test_uninstall_endsTheStarterBeforeTheService_andLeavesNoConsent(deleteData: Bool) throws {
    let world = try World()

    _ = try world.uninstaller.uninstall(deleteData: deleteData)

    #expect(
      world.jobs.bootouts == [StarterJob.label, HostLayout.launchAgentLabel], "the starter first")
    #expect(!world.exists(world.plist), "no login job is left")
    #expect(!world.exists(world.startFolder), "no consent, token or session file")
  }

  @Test func test_uninstall_whileTheStarterJobStays_removesNothing() throws {
    let world = try World()
    world.jobs.staying = [StarterJob.label]

    #expect(throws: UninstallError.self, "it says so") {
      try world.uninstaller.uninstall(deleteData: false)
    }

    #expect(world.untouched, "every file is where it was")
    #expect(world.exists(world.plist), "the job can be found again")
    #expect(!world.jobs.bootouts.contains(HostLayout.launchAgentLabel), "the service runs on")
  }

  @Test func test_uninstall_whileAStarterHoldsTheStore_removesNothing() throws {
    let world = try World()
    let path = world.startFolder.appendingPathComponent("lock").path
    let lock = open(path, O_RDWR | O_CREAT, 0o600)
    try #require(flock(lock, LOCK_EX | LOCK_NB) == 0, "as a starter run by hand would")

    #expect(throws: UninstallError.self, "it says so") {
      try world.uninstaller.uninstall(deleteData: false)
    }
    #expect(world.untouched, "every file is where it was")

    close(lock)
    _ = try world.uninstaller.uninstall(deleteData: false)
    #expect(!world.exists(world.startFolder), "and the next run ends it")
  }

  @Test func test_uninstall_takesTheProgramOfTheAgentsAlong() throws {
    let world = try World()
    let entry = world.layout.binFolder.appendingPathComponent("commline-agent")
    #expect(world.exists(entry), "the install put it there")

    let removed = try world.uninstaller.uninstall(deleteData: false)

    #expect(!world.exists(entry), "it is gone")
    #expect("\(removed)".contains("commline-agent"), "and named among what was removed")
  }
}
