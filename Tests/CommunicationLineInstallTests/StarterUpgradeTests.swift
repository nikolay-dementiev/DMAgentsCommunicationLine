import CommunicationLineInstall
import Darwin
import Foundation
import Testing

private func realUser() -> UInt32 { UInt32(geteuid()) }

private struct World {
  let home: TemporaryHome
  let executables: TemporaryHome
  let layout: HostLayout
  let jobs = LabelledLaunchd()

  init() throws {
    home = try TemporaryHome()
    executables = try TemporaryHome()
    layout = HostLayout(home: home.url)
    try build("old")
    try writeFakeMailPrograms(in: executables.url)
    try install()
  }

  func build(_ version: String) throws {
    for name in ["commline", "commline-agent", "commline-service", "commline-starter"] {
      try Data("\(name) \(version)".utf8).write(
        to: executables.url.appendingPathComponent(name))
    }
  }

  func install() throws {
    let service = FakeOwnerService()
    _ = try Installer(
      layout: layout, executableFolder: executables.url, userID: realUser(), launchd: jobs,
      readiness: AlwaysReady(), connect: { _ in service }
    ).install()
  }

  var starter: StarterJob {
    StarterJob(home: home.url, userID: realUser(), launchd: jobs, patience: 0.2)
  }
  var consent: URL { layout.storeFolder.appendingPathComponent("start/consent.json") }
}

struct StarterUpgradeTests {
  @Test func test_install_overARunningStarter_startsTheNewProgramAndKeepsTheConsent() throws {
    let world = try World()
    try world.starter.load()
    try FileManager.default.createDirectory(
      at: world.consent.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: world.consent)
    try world.build("new")

    try world.install()

    #expect(
      world.jobs.bootstraps.filter { $0 == StarterJob.label }.count == 2, "started again")
    #expect(world.jobs.bootouts.contains(StarterJob.label), "the old one was ended")
    #expect(try world.starter.isLoaded(), "and it runs")
    #expect(
      try String(contentsOf: world.layout.starterBinary, encoding: .utf8)
        == "commline-starter new", "the new program")
    #expect(try Data(contentsOf: world.consent) == Data("{}".utf8), "consent stays")
  }

  @Test func test_install_whereNobodyIsWoken_loadsNoStarter() throws {
    let world = try World()

    try world.install()

    #expect(!world.jobs.bootstraps.contains(StarterJob.label), "only enable loads it")
  }

  @Test func test_install_whenTheStarterCannotBeStartedAgain_hasPlacedTheMailPrograms() throws {
    let world = try World()
    try world.starter.load()
    let mail = world.home.url.appendingPathComponent("Library/Application Support/agent-mail/bin")
    try FileManager.default.removeItem(at: mail)
    world.jobs.refusing = [StarterJob.label]

    #expect(throws: InstallError.self, "it says so") { try world.install() }

    #expect(FileManager.default.fileExists(atPath: mail.path), "and the rest is upgraded")
  }
}
