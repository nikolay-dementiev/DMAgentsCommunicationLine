import CommunicationLineInstall
import Foundation
import Testing

/// `install`, `uninstall` and `owner recover` stop the loaded service only when it is the one of
/// their own home. There is one label per account, so the job that is loaded may belong to any home.
struct OwnHomeServiceTests {
  enum Command: String, CaseIterable {
    case install, uninstall, recover
  }

  /// Counts nothing pending, remembers that it was asked, and can act at that moment.
  private final class SpyCounter: PendingMailCounter, @unchecked Sendable {
    var asked = 0
    var whenAsked: () -> Void = {}

    func pendingCount(database: URL) throws -> Int {
      asked += 1
      whenAsked()
      return 0
    }
  }

  private final class World {
    let home: TemporaryHome
    let other: TemporaryHome
    let programs: TemporaryHome
    let layout: HostLayout
    let launchd = RecordingLaunchd()
    let counter = SpyCounter()
    private let service = FakeOwnerService()

    init() throws {
      home = try TemporaryHome()
      other = try TemporaryHome()
      programs = try TemporaryHome()
      layout = HostLayout(home: home.url)
      for name in [
        HostLayout.clientName, HostLayout.serviceName, HostLayout.starterName,
        HostLayout.agentEntryName,
      ] {
        try Data("binary \(name)".utf8).write(to: programs.url.appendingPathComponent(name))
      }
      try writeFakeMailPrograms(in: programs.url)
    }

    var otherJob: LoadedJob {
      let layout = HostLayout(home: other.url)
      return LoadedJob(plistPath: layout.plistURL.path, programPath: layout.serviceBinary.path)
    }

    func run(_ command: Command) throws {
      switch command {
      case .install:
        _ = try Installer(
          layout: layout, executableFolder: programs.url, userID: 501, launchd: launchd,
          readiness: AlwaysReady(), connect: { [service] _ in service }
        ).install()
      case .uninstall:
        _ = try Uninstaller(layout: layout, userID: 501, launchd: launchd, pendingMail: counter)
          .uninstall(deleteData: true)
      case .recover:
        _ = try OwnerRecovery(
          layout: layout, userID: 501, launchd: launchd, readiness: AlwaysReady()
        ).recover()
      }
    }

    /// What `command` needs to find in the home before it does anything.
    func prepare(for command: Command) throws {
      if command != .install { try run(.install) }
    }

    /// Every file under the home with its content.
    func files() throws -> [String: Data] {
      var found: [String: Data] = [:]
      for path in try FileManager.default.subpathsOfDirectory(atPath: home.url.path) {
        var isFolder: ObjCBool = false
        let full = home.url.appendingPathComponent(path).path
        _ = FileManager.default.fileExists(atPath: full, isDirectory: &isFolder)
        found[path] = isFolder.boolValue ? Data() : try Data(contentsOf: URL(fileURLWithPath: full))
      }
      return found
    }

    /// Runs `command`, which must fail, and checks that it changed nothing at all.
    func expectRefusal(of command: Command, naming parts: [String]) throws {
      let before = try files()
      let calls = launchd.calls
      let asked = counter.asked

      do {
        try run(command)
        Issue.record("\(command) was not refused")
      } catch {
        let text = "\(error)"
        for part in parts {
          #expect(text.contains(part), "\(command): the refusal names \(part): \(text)")
        }
      }

      let after = try files()
      #expect(after == before, "\(command) writes and removes nothing")
      #expect(launchd.calls == calls, "\(command) stops and starts nothing: \(launchd.calls)")
      #expect(counter.asked == asked, "\(command) does not open the database to count the mail")
    }
  }

  @Test(arguments: Command.allCases)
  func test_aJobOfAnotherHome_refusesTheCommandBeforeAnyChange(_ command: Command) throws {
    let world = try World()
    try world.prepare(for: command)
    world.launchd.holds(world.otherJob)

    try world.expectRefusal(
      of: command,
      naming: [
        world.otherJob.plistPath, world.otherJob.programPath, world.layout.home.path,
        "launchctl bootout gui/501/\(HostLayout.launchAgentLabel)",
        "launchctl bootstrap gui/501 '\(world.otherJob.plistPath)'",
      ])
  }

  @Test func test_theCommandThatLoadsTheOtherServiceAgain_isQuotedForAShell() throws {
    let world = try World()
    world.launchd.holds(LoadedJob(plistPath: "/tmp/it's here/l.plist", programPath: "/tmp/p"))

    try world.expectRefusal(
      of: .install, naming: [#"launchctl bootstrap gui/501 '/tmp/it'\''s here/l.plist'"#])
  }

  /// Someone who was refused must not read the message as "run it for the other home instead":
  /// that would remove or change the other installation.
  @Test func test_theRefusal_doesNotSendTheUserToTheOtherHome() throws {
    let world = try World()
    try world.run(.install)
    world.launchd.holds(world.otherJob)

    let error = #expect(throws: OtherHomeService.self, "refused as another home's service") {
      try world.run(.uninstall)
    }

    #expect(
      !"\(String(describing: error))".contains("Run the command for the home"), "\(error as Any)")
  }

  @Test(arguments: Command.allCases)
  func test_oneLineThatIsNotThisHomes_isEnoughToRefuse(_ command: Command) throws {
    for foreign in ["plist", "program"] {
      let world = try World()
      try world.prepare(for: command)
      let own = world.layout
      world.launchd.holds(
        LoadedJob(
          plistPath: foreign == "plist" ? world.otherJob.plistPath : own.plistURL.path,
          programPath: foreign == "program" ? world.otherJob.programPath : own.serviceBinary.path))

      try world.expectRefusal(of: command, naming: [world.other.url.path])
    }
  }

  @Test(arguments: Command.allCases)
  func test_anUnreadableAnswer_refusesTheCommandBeforeAnyChange(_ command: Command) throws {
    let world = try World()
    try world.prepare(for: command)
    world.launchd.failsToAnswer(.launchd("the path line could not be read"))

    try world.expectRefusal(of: command, naming: ["the path line could not be read"])
  }

  @Test(arguments: Command.allCases)
  func test_theJobOfThisHome_isStoppedAsBefore(_ command: Command) throws {
    let world = try World()
    try world.run(.install)
    let before = world.launchd.calls.count

    try world.run(command)

    let stop = "bootout uid=501 \(HostLayout.launchAgentLabel)"
    #expect(world.launchd.calls.dropFirst(before).first == stop, "\(command) stops its own job")
  }

  @Test(arguments: Command.allCases)
  func test_theJobOfThisHome_spelledThroughALink_isStillItsOwn(_ command: Command) throws {
    let world = try World()
    try world.run(.install)
    // `/tmp` is a link to `/private/tmp`: launchd may report either spelling.
    world.launchd.holds(
      LoadedJob(
        plistPath: "/private" + world.layout.plistURL.path,
        programPath: "/private" + world.layout.serviceBinary.path))

    try world.run(command)

    #expect(
      world.launchd.calls.contains("bootout uid=501 \(HostLayout.launchAgentLabel)"),
      "\(command) recognises its own job")
  }

  @Test(arguments: Command.allCases)
  func test_noLoadedJob_stopsNothingAndTheCommandRuns(_ command: Command) throws {
    let world = try World()
    try world.prepare(for: command)
    if command != .install {
      try world.launchd.bootout(label: HostLayout.launchAgentLabel, userID: 501)
    }
    let before = world.launchd.calls.count

    try world.run(command)

    #expect(
      !world.launchd.calls.dropFirst(before).contains { $0.hasPrefix("bootout") },
      "\(command) has nothing to stop")
  }

  @Test func test_uninstall_asksAgainRightBeforeItStopsTheJob() throws {
    let world = try World()
    try world.run(.install)
    let otherJob = world.otherJob
    world.counter.whenAsked = { [launchd = world.launchd] in launchd.holds(otherJob) }
    let before = try world.files()
    let calls = world.launchd.calls

    #expect(throws: OtherHomeService.self, "the job changed while the mail was counted") {
      try world.run(.uninstall)
    }

    #expect(world.counter.asked == 1, "the first check passed and the mail was counted")
    #expect(world.launchd.calls == calls, "the other job is not stopped")
    let after = try world.files()
    #expect(after.keys.sorted() == before.keys.sorted(), "nothing is removed")
  }
}
