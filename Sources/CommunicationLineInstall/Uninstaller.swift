import CommunicationLineApplication
import CommunicationLineStore
import CommunicationLineWire
import Darwin
import Foundation

/// Counts the mail that nobody has acknowledged yet, so that deleting the data never loses it.
public protocol PendingMailCounter {
  func pendingCount(database: URL) throws -> Int
}

/// Reads the count from the database of the store.
public struct StorePendingMailCounter: PendingMailCounter {
  public init() {}

  public func pendingCount(database: URL) throws -> Int {
    let store = try SQLiteStore.open(
      at: database, busyTimeoutMilliseconds: 5000, migrations: SchemaMigrations.all)
    defer { store.close() }
    return try SQLiteHealthStore(store: store).totalPending()
  }
}

public enum UninstallError: Error, Equatable {
  case refusedAsRoot
  case notInstalled
  /// Deleting the data was asked for, but this much mail is still waiting. Nothing was deleted.
  case pendingMail(count: Int, storeFolder: String)
  /// The manifest names a path outside the home folder, so it is not trusted.
  case unsafeManifest(String)
  /// The mail manifest, or what stands where it says the programs are, is not to be trusted.
  case unsafeMailInstall(String)
  /// Deleting the data was asked for where only the mail programs are installed.
  case noStore
  /// A service still holds the store: launchd did not own it, or started it again.
  case serviceRunning(storeFolder: String)
  case launchd(String)
  /// launchd failed in a way that has its own sentence: it could not be run, or it did not say.
  case launchdUnavailable(String)
  case filesystem(String)
  /// The login item of `mail-wake` could not be switched off, so its program stays.
  case mailWake(String)
  /// The program that wakes sessions could not be ended, so nothing of it is removed.
  case starter(String)
}

extension UninstallError: CustomStringConvertible {
  public var description: String {
    switch self {
    case .refusedAsRoot:
      return "uninstall runs under your own account; it does not run as root"
    case .notInstalled:
      return "commline is not installed here: there is no manifest to uninstall from"
    case .pendingMail(let count, let storeFolder):
      return
        "\(count) message(s) are still pending, so nothing was deleted; "
        + "read and acknowledge them first, or keep the data in \(storeFolder). "
        + "The service may have been stopped: run commline install to start it again"
    case .unsafeManifest(let path):
      return "the manifest names a path outside the home folder: \(path); nothing was removed"
    case .unsafeMailInstall(let reason): return "\(reason); nothing was removed"
    case .noStore:
      return
        "only the mail programs are installed here, and --delete-data deletes the store of commline: "
        + "run commline uninstall without it; a store kept by an earlier uninstall is deleted by "
        + "commline install and then commline uninstall --delete-data; nothing was removed"
    case .serviceRunning(let storeFolder):
      return
        "a commline service is still running on \(storeFolder), so nothing was deleted; "
        + "stop it and run the command again. The launchd job was stopped: "
        + "run commline install to start it again"
    case .launchd(let reason): return "launchd refused the request: \(reason)"
    case .launchdUnavailable(let sentence): return sentence
    case .filesystem(let reason): return "a file could not be removed: \(reason)"
    case .starter(let reason):
      return
        "the program that wakes sessions could not be ended (\(reason)); nothing was removed. "
        + "End it, then run this command again"
    case .mailWake(let reason):
      return
        "the login item of mail-wake could not be switched off (\(reason)); nothing was removed. "
        + "Run commline mail-wake disable and fix what it says, then run this command again"
    }
  }
}

public struct UninstallReport: Equatable, Sendable {
  public let removed: [String]
  /// Nil when only the mail programs were installed.
  public let storeFolder: String?
  public let storeDeleted: Bool
  /// The folders with the files of an install made by hand, which uninstall keeps.
  public let mailRollbacks: [String]
  public let home: String
  /// Files in the folder of the notification program that this product did not write.
  public var left: [String] = []
}

/// Removes what the install wrote, as the manifest lists it, and nothing else. The store folder
/// (the database and the tokens) stays unless the caller asks to delete it and no mail is pending.
public struct Uninstaller {
  private let layout: HostLayout
  private let userID: UInt32
  private let launchd: any LaunchdControl
  private let pendingMail: any PendingMailCounter
  private let storeLock: any StoreLocking
  private let starterLock: any StoreLocking

  public init(
    layout: HostLayout, userID: UInt32, launchd: any LaunchdControl,
    pendingMail: any PendingMailCounter, storeLock: any StoreLocking = FileStoreLock(),
    starterLock: any StoreLocking = FileStoreLock(name: "lock")
  ) {
    self.layout = layout
    self.userID = userID
    self.launchd = launchd
    self.pendingMail = pendingMail
    self.storeLock = storeLock
    self.starterLock = starterLock
  }

  public func uninstall(deleteData: Bool) throws -> UninstallReport {
    guard userID != 0 else { throw UninstallError.refusedAsRoot }
    // Read before launchd is asked anything: a mail install that cannot be trusted refuses it all.
    let mail = try installedMail()
    // A launch agent with no manifest is an install of commline that lost it, not a mail-only one.
    let commlineFiles = [layout.manifestURL, layout.plistURL]
    if let mail, !commlineFiles.contains(where: { FileManager.default.fileExists(atPath: $0.path) })
    {
      return try removeMailOnly(mail, deleteData: deleteData)
    }
    let manifest = try readManifest()
    try requireRecognised(manifest)
    // Asked before the count: counting opens the database, which is a write when a migration is due.
    if !manifest.registrations.isEmpty { try throughLaunchd { _ = try service.isLoaded() } }
    if deleteData { try requireNoPendingMail(manifest) }
    // The program a login item runs is not removed from under it; this comes after every refusal
    // that needs no change on the host.
    if mail != nil { try disableMailWake() }
    // Held until its files are gone, so that no starter begins between the two.
    let starter = try endStarter(manifest)
    defer { starter.release() }
    let stopped = try unregister(manifest)
    do {
      return try removeEverything(manifest, mail: mail, deleteData: deleteData)
    } catch UninstallError.filesystem(let reason) where stopped {
      throw UninstallError.filesystem(
        reason + "; the service of this home was stopped: run commline install to start it again")
    }
  }

  private func removeEverything(_ manifest: Manifest, mail: MailManifest?, deleteData: Bool) throws
    -> UninstallReport
  {
    // The lock is taken before the last count and kept until the store is gone: no service can
    // start in between and take mail the count did not see.
    let holding = deleteData ? try acquireStore(manifest) : nil
    defer { holding?.release() }
    if deleteData { try requireNoPendingMail(manifest) }
    // Before anything of commline, so that a failure here leaves `commline install` to run.
    let mailRemoval = try mail.map(removeMail)
    var removed = mailRemoval?.removed ?? []
    removed += try remove(manifest)
    // The store goes before the manifest, so that a failure here can be retried.
    if deleteData { try removeStore(manifest) } else { removed += try removeRunnerFiles(manifest) }
    removed += try removeManifest()
    // Best effort, as for the program folder: it stays when something else lives in it.
    if deleteData { rmdir(layout.supportFolder.path) }
    return UninstallReport(
      removed: removed, storeFolder: manifest.storeFolder, storeDeleted: deleteData,
      mailRollbacks: mail.map(rollbackFolders) ?? [], home: layout.home.path,
      left: mailRemoval?.left ?? [])
  }

  // MARK: - The mail programs

  private var mailLayout: MailLayout { MailLayout(home: layout.home) }

  /// Nil when commline did not install mail programs here; one made by hand is not ours.
  private func installedMail() throws -> MailManifest? {
    do {
      guard try FileKind(at: mailLayout.manifestURL) != .absent else { return nil }
      try mailLayout.requirePlainPlaces()
      return try mailLayout.trustedManifest()
    } catch InstallError.mailRefused(let reason) {
      throw UninstallError.unsafeMailInstall(reason)
    } catch {
      throw UninstallError.unsafeMailInstall("the mail folder could not be checked: \(error)")
    }
  }

  private func disableMailWake() throws {
    let job = MailWakeJob(home: layout.home, userID: userID, launchd: launchd)
    guard job.hasPlist else { return }
    do {
      _ = try job.disable()
    } catch {
      throw UninstallError.mailWake("\(error)")
    }
  }

  /// The job first, then the lock: a starter that was started by hand holds it too.
  private func endStarter(_ manifest: Manifest) throws -> any StoreLockHolding {
    do {
      let job = StarterJob(home: layout.home, userID: userID, launchd: launchd)
      if job.hasPlist { try job.unload() }
      let folder = URL(fileURLWithPath: manifest.storeFolder, isDirectory: true)
      return try starterLock.lock(
        storeFolder: folder.appendingPathComponent(ServiceFiles.startFolderName, isDirectory: true))
    } catch StoreLockError.held {
      throw UninstallError.starter("a commline-starter still runs on \(manifest.storeFolder)")
    } catch {
      throw UninstallError.starter("\(error)")
    }
  }

  private func removeMailOnly(_ mail: MailManifest, deleteData: Bool) throws -> UninstallReport {
    guard !deleteData else { throw UninstallError.noStore }
    try disableMailWake()
    let removal = try removeMail(mail)
    return UninstallReport(
      removed: removal.removed, storeFolder: nil, storeDeleted: false,
      mailRollbacks: rollbackFolders(mail), home: layout.home.path, left: removal.left)
  }

  /// Removes the programs the manifest names and then the manifest. Nothing else in the folder is
  /// touched: the mail data and the rollback folders are not listed as programs.
  private func removeMail(_ mail: MailManifest) throws -> (removed: [String], left: [String]) {
    var removed: [String] = []
    // A take-over that stopped before this move would leave a list no later install can match.
    do {
      _ = try mailLayout.moveHandMadeManifest(into: mail.rollbacks, with: HostMailFiles())
    } catch {
      throw UninstallError.filesystem("manifest.txt could not be moved: \(error)")
    }
    for file in mail.programs {
      let path = mailLayout.program(file.name).path
      if try unlinkFile(path) { removed.append(path) }
    }
    rmdir(mailLayout.binFolder.path)
    let notifier: (removed: [String], left: [String])
    do {
      // No tool is run by a removal.
      notifier = try NotifierBundle(mail: mailLayout, tools: ProcessRunner())
        .remove(listed: mail.notifier)
    } catch {
      throw UninstallError.filesystem("commline.app could not be removed: \(error)")
    }
    removed += notifier.removed
    if try unlinkFile(mailLayout.manifestURL.path) { removed.append(mailLayout.manifestURL.path) }
    return (removed, notifier.left)
  }

  private func rollbackFolders(_ mail: MailManifest) -> [String] {
    mail.rollbacks.map { mailLayout.folder.appendingPathComponent($0.folder).path }
  }

  // MARK: - Steps

  private func readManifest() throws -> Manifest {
    guard FileManager.default.fileExists(atPath: layout.manifestURL.path) else {
      throw UninstallError.notInstalled
    }
    do {
      return try Manifest.read(from: layout.manifestURL)
    } catch {
      throw UninstallError.filesystem("\(layout.manifestURL.path) is unreadable: \(error)")
    }
  }

  private func requireRecognised(_ manifest: Manifest) throws {
    if let path = ManifestPolicy(layout: layout).firstRefusedEntry(in: manifest) {
      throw UninstallError.unsafeManifest(path)
    }
    // A registration goes straight to launchd, so only the one this install makes is accepted.
    for case .launchAgent(let label, let owner) in manifest.registrations
    where label != HostLayout.launchAgentLabel || owner != userID {
      throw UninstallError.unsafeManifest("launch agent \(label) of user \(owner)")
    }
  }

  private func acquireStore(_ manifest: Manifest) throws -> any StoreLockHolding {
    do {
      return try storeLock.lock(storeFolder: URL(fileURLWithPath: manifest.storeFolder))
    } catch StoreLockError.held {
      throw UninstallError.serviceRunning(storeFolder: manifest.storeFolder)
    } catch {
      throw UninstallError.filesystem("the store could not be locked: \(error)")
    }
  }

  private func requireNoPendingMail(_ manifest: Manifest) throws {
    let database = URL(fileURLWithPath: manifest.storeFolder, isDirectory: true)
      .appendingPathComponent(layout.databaseURL.lastPathComponent)
    guard FileManager.default.fileExists(atPath: database.path) else { return }
    let count: Int
    do {
      count = try pendingMail.pendingCount(database: database)
    } catch {
      throw UninstallError.filesystem("the pending mail could not be counted: \(error)")
    }
    if count > 0 {
      throw UninstallError.pendingMail(count: count, storeFolder: manifest.storeFolder)
    }
  }

  /// A manifest that passed `requireRecognised` can register nothing but this product's own launch
  /// agent for this user, so a registration means: stop the service of this home.
  private func unregister(_ manifest: Manifest) throws -> Bool {
    guard !manifest.registrations.isEmpty else { return false }
    var stopped = false
    try throughLaunchd { stopped = try service.unloadIfLoaded() }
    return stopped
  }

  private var service: HomeService {
    HomeService(layout: layout, userID: userID, launchd: launchd)
  }

  /// The refusal of another home's service keeps its own words; every other failure is launchd's.
  private func throughLaunchd(_ body: () throws -> Void) throws {
    do {
      try body()
    } catch let error as OtherHomeService {
      throw error
    } catch InstallError.launchd(let reason) {
      throw UninstallError.launchd(reason)
    } catch let error as InstallError {
      throw UninstallError.launchdUnavailable("\(error)")
    } catch {
      throw UninstallError.launchd("\(error)")
    }
  }

  private func remove(_ manifest: Manifest) throws -> [String] {
    let manifestPath = layout.manifestURL.path
    var removed: [String] = []
    for path in manifest.files where path != manifestPath {
      if try unlinkFile(path) { removed.append(path) }
    }
    // By its own path and not through the manifest, which an older commline reads too and would
    // refuse for a program it does not know.
    for program in [layout.starterBinary, layout.agentEntryBinary] {
      if try unlinkFile(program.path) { removed.append(program.path) }
    }
    // The link setup makes for Codex, and only while it leads to the program removed above. What
    // cannot be read as that link is not ours.
    let link = layout.agentEntryLink.path
    let leads = try? FileManager.default.destinationOfSymbolicLink(atPath: link)
    if leads == layout.agentEntryBinary.path, try unlinkFile(link) { removed.append(link) }
    for folder in manifest.folders where FileManager.default.fileExists(atPath: folder) {
      do {
        try FileManager.default.removeItem(atPath: folder)
      } catch {
        throw UninstallError.filesystem("\(folder): \(error)")
      }
      removed.append(folder)
    }
    // Best effort: the folder stays when the user put something in it, and that is fine.
    rmdir(layout.binFolder.path)
    return removed
  }

  /// The manifest goes last, so a run that stops half way can be repeated.
  private func removeManifest() throws -> [String] {
    try unlinkFile(layout.manifestURL.path) ? [layout.manifestURL.path] : []
  }

  /// Removes one file, never a folder. A file that is already gone is fine.
  private func unlinkFile(_ path: String) throws -> Bool {
    if unlink(path) == 0 { return true }
    if errno == ENOENT { return false }
    throw UninstallError.filesystem("\(path): \(String(cString: strerror(errno)))")
  }

  /// The files of the runner say nothing without a program that reads them. Only its own names
  /// are removed, and only from a real folder.
  private func removeRunnerFiles(_ manifest: Manifest) throws -> [String] {
    let folder = manifest.storeFolder + "/" + ServiceFiles.startFolderName
    var status = stat()
    guard lstat(folder, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else { return [] }
    let sessions = folder + "/" + ServiceFiles.sessionFolderName
    if lstat(sessions, &status) == 0, status.st_mode & S_IFMT == S_IFDIR {
      do {
        for name in try FileManager.default.contentsOfDirectory(atPath: sessions) {
          _ = try unlinkFile(sessions + "/" + name)
        }
      } catch let error as UninstallError {
        throw error
      } catch {
        throw UninstallError.filesystem("\(sessions): \(error)")
      }
      rmdir(sessions)
    }
    for name in ServiceFiles.startFileNames { _ = try unlinkFile(folder + "/" + name) }
    // Best effort: the folder stays when the user put something in it.
    return rmdir(folder) == 0 ? [folder] : []
  }

  private func removeStore(_ manifest: Manifest) throws {
    if FileManager.default.fileExists(atPath: manifest.storeFolder) {
      do {
        try FileManager.default.removeItem(atPath: manifest.storeFolder)
      } catch {
        throw UninstallError.filesystem("\(manifest.storeFolder): \(error)")
      }
    }
  }
}
