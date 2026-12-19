import CommunicationLineInstall
import Foundation
import Testing

/// An install made by hand, as a host that used the mail programs before has it.
extension MailWorld {
  var handMadeManifest: URL { folder.appendingPathComponent("manifest.txt") }

  /// An installer on the same home whose writes all work: the next run after a stopped one.
  func healthyInstaller() -> Installer {
    let service = FakeOwnerService()
    return Installer(
      layout: HostLayout(home: home.url), executableFolder: executables.url, userID: 501,
      launchd: launchd, readiness: AlwaysReady(), connect: { _ in service })
  }

  func installer(at time: Date) -> Installer {
    let service = FakeOwnerService()
    return Installer(
      layout: HostLayout(home: home.url), executableFolder: executables.url, userID: 501,
      launchd: launchd, readiness: AlwaysReady(), connect: { _ in service }, now: { time })
  }

  static func handMadeManifestText(of names: [String] = MailWorld.handMadeNames) -> String {
    let lines = names.map { "\(sha256("old \($0)"))  \($0)" }
    return (["commit 0000000000000000000000000000000000000000", "built 2000-01-01 make"] + lines)
      .joined(separator: "\n") + "\n"
  }

  func installByHand() throws {
    // A hand-made `bin/` holds exactly the five, also when an install of ours was there before.
    for ours in ["mail-hook", "mail-wake"] {
      let program = bin.appendingPathComponent(ours)
      if FileManager.default.fileExists(atPath: program.path) {
        try FileManager.default.removeItem(at: program)
      }
    }
    for name in Self.handMadeNames {
      let program = bin.appendingPathComponent(name)
      try write("old \(name)", to: program)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    }
    try write(Self.handMadeManifestText(), to: handMadeManifest)
    try write("mail", to: folder.appendingPathComponent("state/alice/ledger.jsonl"))
    try write("settings", to: home.url.appendingPathComponent(".config/agent-mail/settings.json"))
  }

  func mailData() throws -> [String: String] {
    try snapshot().filter { $0.key.contains("/state") || $0.key.contains(".config/") }
  }

  /// The end state of a taken-over install: new programs, the old ones and the old manifest kept.
  func expectTakenOver(data: [String: String], _ comment: String) throws {
    for name in Self.names {
      let now = try String(contentsOf: bin.appendingPathComponent(name), encoding: .utf8)
      #expect(now == "new \(name)", "\(comment): \(name) is replaced")
    }
    #expect(
      !FileManager.default.fileExists(atPath: handMadeManifest.path),
      "\(comment): the old manifest moved")
    let document = try #require(
      try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
    let rollbacks = try #require(document["rollbacks"] as? [[String: Any]])
    let record = try #require(rollbacks.last, "\(comment): the rollback is recorded")
    let kept = folder.appendingPathComponent(try #require(record["folder"] as? String))
    for name in Self.handMadeNames {
      let old = try String(contentsOf: kept.appendingPathComponent(name), encoding: .utf8)
      #expect(old == "old \(name)", "\(comment): \(name) is kept")
    }
    let oldManifest = try String(
      contentsOf: kept.appendingPathComponent("manifest.txt"), encoding: .utf8)
    #expect(oldManifest == Self.handMadeManifestText(), "\(comment): the old manifest is kept")
    let files = try #require(record["files"] as? [[String: String]])
    #expect(
      files.first { $0["name"] == "agent-mail" }?["sha256"] == Self.sha256("old agent-mail"),
      "\(comment): with the hash it had")
    #expect(try mailData() == data, "\(comment): the mail data is byte-identical")
  }
}

/// Fails on every write after the first `allowed`, as a run that is stopped there does.
private final class StoppingFiles: MailFiles, @unchecked Sendable {
  struct Stopped: Error {}

  private let lock = NSLock()
  private var left: Int
  private let host = HostMailFiles()

  init(allowed: Int) { left = allowed }

  private func step() throws {
    try lock.withLock {
      guard left > 0 else { throw Stopped() }
      left -= 1
    }
  }

  func makeFolder(_ url: URL, mode: Int) throws {
    try step()
    try host.makeFolder(url, mode: mode)
  }

  func write(_ data: Data, to url: URL, mode: mode_t) throws {
    try step()
    try host.write(data, to: url, mode: mode)
  }

  func move(_ source: URL, to target: URL) throws {
    try step()
    try host.move(source, to: target)
  }
}

struct MailAdoptionTests {
  @Test func test_anExactHandMadeInstall_isTakenOverWithARollbackCopy() throws {
    let world = try MailWorld()
    try world.installByHand()
    let data = try world.mailData()

    let report = try world.installer.installMailPrograms()

    let kept = try #require(report.rollbackFolder, "the report names the rollback folder")
    #expect(FileManager.default.fileExists(atPath: kept + "/manifest.txt"), "it is that folder")
    #expect(!report.upgraded, "it was not an install of ours")
    try world.expectTakenOver(data: data, "one run")
  }

  @Test(arguments: [
    "differing hash", "unknown entry", "link", "missing program", "missing manifest",
    "unreadable line", "sixth line", "missing line", "no bin",
  ])
  func test_anInexactHandMadeInstall_isRefusedAndNothingIsWritten(fault: String) throws {
    let world = try MailWorld()
    try world.installByHand()
    let manager = FileManager.default
    let flip = world.bin.appendingPathComponent("mail-flip")
    var named = "mail-flip"
    switch fault {
    case "differing hash": try world.write("rebuilt", to: flip)
    case "unknown entry":
      try world.write("x", to: world.bin.appendingPathComponent(".DS_Store"))
      named = ".DS_Store"
    case "link":
      try manager.removeItem(at: flip)
      try manager.createSymbolicLink(
        at: flip, withDestinationURL: world.bin.appendingPathComponent("agent-mail"))
    case "missing program": try manager.removeItem(at: flip)
    case "missing manifest":
      try manager.removeItem(at: world.handMadeManifest)
      named = "manifest.txt"
    case "unreadable line":
      try world.write(
        MailWorld.handMadeManifestText() + "something else\n", to: world.handMadeManifest)
      named = "something else"
    case "sixth line":
      try world.write(
        MailWorld.handMadeManifestText(of: MailWorld.handMadeNames + ["mail-more"]),
        to: world.handMadeManifest)
      named = "mail-more"
    case "missing line":
      try world.write(
        MailWorld.handMadeManifestText(of: MailWorld.handMadeNames.filter { $0 != "mail-flip" }),
        to: world.handMadeManifest)
    default:
      try manager.removeItem(at: world.bin)
      named = "bin"
    }
    let before = try world.snapshot()

    let error = #expect(throws: InstallError.self) { _ = try world.installer.install() }

    let message = "\(try #require(error))"
    #expect(message.contains(named), "the difference is named: \(message)")
    #expect(message.contains("aside"), "and the way forward: \(message)")
    #expect(try world.snapshot() == before, "nothing is written")
    #expect(world.launchd.calls.isEmpty, "the service is not touched")
  }

  @Test func test_aHandMadeInstallBehindALinkedFolder_isRefusedAndNothingIsWritten() throws {
    let world = try MailWorld()
    try world.installByHand()
    let manager = FileManager.default
    let elsewhere = world.home.url.appendingPathComponent("elsewhere")
    try manager.moveItem(at: world.folder, to: elsewhere)
    try manager.createSymbolicLink(at: world.folder, withDestinationURL: elsewhere)
    let before = try world.snapshot()

    let error = #expect(throws: InstallError.self) {
      _ = try world.installer.installMailPrograms()
    }

    let message = "\(try #require(error))"
    #expect(message.contains("is not a folder of its own"), "the link is named: \(message)")
    #expect(try world.snapshot() == before, "nothing is written through it")
  }

  @Test func test_twoTakeOversInOneSecond_keepTwoRollbackFolders() throws {
    let world = try MailWorld()
    var folders: [String] = []
    for _ in 0..<2 {
      try world.installByHand()
      try? FileManager.default.removeItem(at: world.manifest)
      let installer = world.installer(at: Date(timeIntervalSince1970: 0))
      folders.append(try #require(try installer.installMailPrograms().rollbackFolder))
    }

    #expect(
      folders.map { URL(fileURLWithPath: $0).lastPathComponent }
        == ["rollback-19700101-000000", "rollback-19700101-000000-2"],
      "the second does not write into the first")
  }

  @Test func test_everyDifferenceIsNamedAtOnce() throws {
    let world = try MailWorld()
    try world.installByHand()
    try world.write("rebuilt", to: world.bin.appendingPathComponent("mail-flip"))
    try world.write("x", to: world.bin.appendingPathComponent("notes"))

    let error = #expect(throws: InstallError.self) {
      _ = try world.installer.installMailPrograms()
    }

    let message = "\(try #require(error))"
    #expect(message.contains("mail-flip") && message.contains("notes"), "both: \(message)")
  }

  @Test func test_aTakeOverStoppedAfterAnyWrite_isFinishedByTheNextRun() throws {
    var stops = 0
    while true {
      let world = try MailWorld(files: StoppingFiles(allowed: stops))
      try world.installByHand()
      let data = try world.mailData()
      do {
        _ = try world.installer.installMailPrograms()
        break
      } catch {
        _ = try world.healthyInstaller().installMailPrograms()
        try world.expectTakenOver(data: data, "stopped after \(stops) writes")
      }
      stops += 1
    }
    #expect(stops >= 12, "every write of a take-over was a stopping point: \(stops)")
  }

  private func uninstall(_ world: MailWorld) throws {
    _ = try Uninstaller(
      layout: HostLayout(home: world.home.url), userID: 501, launchd: world.launchd,
      pendingMail: StorePendingMailCounter()
    ).uninstall(deleteData: false)
  }

  /// Finder leaves such a file, and uninstall keeps what it did not place.
  @Test func test_installAfterUninstall_withAFileLeftInBin_goesThrough() throws {
    let world = try MailWorld()
    _ = try world.installer.installMailPrograms()
    try world.write("x", to: world.bin.appendingPathComponent(".DS_Store"))
    try uninstall(world)

    _ = try world.healthyInstaller().installMailPrograms()

    let program = world.bin.appendingPathComponent("agent-mail")
    #expect(try Data(contentsOf: program) == Data("new agent-mail".utf8), "it is placed again")
  }

  @Test func test_uninstallOfAStoppedTakeOver_leavesAHomeThatInstallsAgain() throws {
    // Stopped where our manifest is written and the old one has not moved yet.
    let world = try MailWorld(files: StoppingFiles(allowed: 8))
    try world.installByHand()
    #expect(throws: InstallError.self) { _ = try world.installer.installMailPrograms() }
    #expect(
      FileManager.default.fileExists(atPath: world.handMadeManifest.path), "it has not moved")

    try uninstall(world)

    #expect(
      !FileManager.default.fileExists(atPath: world.handMadeManifest.path),
      "uninstall finishes the move")
    let kept = try world.snapshot().keys.filter { $0.hasSuffix("manifest.txt") }
    #expect(kept.count == 1 && kept.allSatisfy { $0.contains("rollback-") }, "kept: \(kept)")
    _ = try world.healthyInstaller().installMailPrograms()
  }

  @Test func test_aTakeOverThatFails_saysWhereTheOldFilesAreKept() throws {
    let world = try MailWorld(files: StoppingFiles(allowed: 10))
    try world.installByHand()

    let error = #expect(throws: InstallError.self) {
      _ = try world.installer.installMailPrograms()
    }

    let message = "\(try #require(error))"
    #expect(message.contains(world.folder.path + "/rollback-"), "where they are: \(message)")
  }

  private func setMode(_ mode: Int, _ folder: URL) throws {
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path)
  }

  @Test func test_aMailFolderThatCannotBeRead_refusesInstallAndUninstallAndSaysSo() throws {
    let world = try MailWorld()
    _ = try world.installer.installMailPrograms()
    try setMode(0o000, world.bin)
    defer { try? setMode(0o700, world.bin) }

    let install = #expect(throws: InstallError.self) {
      _ = try world.installer.installMailPrograms()
    }
    let removal = #expect(throws: UninstallError.self) { try uninstall(world) }

    let installMessage = "\(try #require(install))"
    #expect(installMessage.contains("could not be checked"), "what failed: \(installMessage)")
    #expect(installMessage.contains("nothing was changed"), "nothing was: \(installMessage)")
    let removalMessage = "\(try #require(removal))"
    #expect(removalMessage.contains("could not be checked"), "what failed: \(removalMessage)")
    #expect(removalMessage.contains("nothing was removed"), "nothing was: \(removalMessage)")
  }

  /// The message of a failed uninstall says to run `commline install`, so commline must still be there.
  @Test func test_uninstallThatCannotRemoveAMailProgram_leavesCommlineInPlace() throws {
    let world = try MailWorld()
    _ = try world.installer.install()
    try setMode(0o500, world.bin)
    defer { try? setMode(0o700, world.bin) }

    #expect(throws: (any Error).self) { try uninstall(world) }

    let client = HostLayout(home: world.home.url).clientBinary
    #expect(FileManager.default.fileExists(atPath: client.path), "commline was not removed first")
  }

  @Test func test_uninstallWithoutTheCommlineManifest_whileItsAgentIsThere_removesNothing() throws {
    let world = try MailWorld()
    _ = try world.installer.install()
    try FileManager.default.removeItem(at: HostLayout(home: world.home.url).manifestURL)
    let before = try world.snapshot()

    #expect(throws: UninstallError.notInstalled) { try uninstall(world) }
    #expect(try world.snapshot() == before, "it is not taken for a mail-only install")
  }

  @Test(arguments: [false, true])
  func test_aWriteFailureSaysWhatIsInstalledAndToRunAgain(mailOnly: Bool) throws {
    let world = try MailWorld(files: StoppingFiles(allowed: 3))

    let error = #expect(throws: InstallError.self) {
      if mailOnly {
        _ = try world.installer.installMailPrograms()
      } else {
        _ = try world.installer.install()
      }
    }

    let message = "\(try #require(error))"
    #expect(message.contains("mail programs were not all placed"), "what failed: \(message)")
    #expect(message.contains("run the same command again"), "what to do: \(message)")
    #expect(
      message.contains("commline and its service are installed") == !mailOnly,
      "what already works: \(message)")
    #expect(!message.contains("nothing was changed"), "it is not claimed: \(message)")
  }

  @Test func test_aFirstInstallStoppedAfterAnyWrite_isFinishedByTheNextRun() throws {
    var stops = 0
    while true {
      let world = try MailWorld(files: StoppingFiles(allowed: stops))
      do {
        _ = try world.installer.installMailPrograms()
        break
      } catch {
        _ = try world.healthyInstaller().installMailPrograms()
        for name in MailWorld.names {
          let program = world.bin.appendingPathComponent(name)
          #expect(try Data(contentsOf: program) == Data("new \(name)".utf8), "\(stops): \(name)")
        }
      }
      stops += 1
    }
    #expect(stops >= 8, "every write was a stopping point: \(stops)")
  }
}
