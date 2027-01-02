import CommunicationLineStore
import CommunicationLineWire
import Foundation

public enum InstallError: Error, Equatable {
  /// Install runs under the owner's account and never as root.
  case refusedAsRoot
  /// There is no manifest, so there is nothing to recover the owner token of.
  case notInstalled
  case missingExecutable(String)
  case serviceNotReady(String)
  /// The service already has an owner credential but the token file is gone. It is not replaced.
  case ownerCredentialUnavailable
  case ownerTokenNotWritten(String)
  case launchd(String)
  /// `launchctl print` failed in a way that does not mean "no such service", so it is not known
  /// whether the service is loaded.
  case launchdAnswerUnreadable(target: String, reason: String)
  /// `launchctl` could not be started at all.
  case launchdNotRun(String)
  /// The programs and the plist are written, and launchd did not start the service.
  case serviceNotStarted(target: String, plist: String, reason: String)
  case filesystem(String)
  /// What is in the mail folder is not something this install may write over.
  case mailRefused(String)
  /// The mail programs were checked and then one of the writes failed.
  case mailIncomplete(reason: String, serviceInstalled: Bool, mailFolder: String?)
  /// The failure came after this run stopped the service of this home and before it started it
  /// again, so the service is not running.
  indirect case serviceStopped(InstallError)
  /// The failure came after the owner token was replaced, so the new token is in `file`.
  indirect case afterTokenReplaced(file: String, InstallError)
}

extension InstallError: CustomStringConvertible {
  public var description: String { message(naming: "") }

  /// The same, with `home` in every command it names: the words that point a command at the home
  /// the failure is about, empty for the person's own.
  public func message(naming home: String) -> String {
    switch self {
    case .refusedAsRoot:
      return "install runs under your own account; it does not run as root"
    case .notInstalled:
      return "commline is not installed here: there is no manifest, so there is no owner to recover"
    case .missingExecutable(let name):
      return "\(name) was not found next to commline"
    case .serviceNotReady(let reason):
      return "the service did not start: \(reason)"
    case .ownerCredentialUnavailable:
      return
        "the service already has an owner credential but the owner token file is missing; "
        + "the credential was not replaced; run `commline owner recover\(home)` to get a new one"
    case .ownerTokenNotWritten(let reason):
      return
        "the owner token could not be written: \(reason); run `commline owner recover\(home)` again"
    case .launchd(let reason): return "launchd refused the request: \(reason)"
    case .launchdAnswerUnreadable(let target, let reason):
      return "launchd could not say whether the service \(target) is loaded: \(reason); "
        + "nothing was changed; fix the graphical session of this account and run the command again"
    case .launchdNotRun(let reason): return "launchd could not be run: \(reason)"
    case .serviceNotStarted(let target, let plist, let reason):
      return "launchd could not start the service \(target) from \(plist): \(reason); "
        + "the programs and the plist are written and the service is not running; "
        + "run commline install\(home) again"
    case .filesystem(let reason): return "a file could not be written: \(reason)"
    case .mailRefused(let reason):
      return "the mail programs were not installed: \(reason); nothing was changed"
    case .mailIncomplete(let reason, let serviceInstalled, let mailFolder):
      let kept = mailFolder.map {
        "; the files of the install made by hand are kept in \($0)/rollback-*"
      }
      return (serviceInstalled ? "commline and its service are installed, but " : "")
        + "the mail programs were not all placed: \(reason); fix the cause and run the same command "
        + "again, it finishes them" + (kept ?? "")
    case .serviceStopped(let cause):
      return "\(cause.message(naming: home)); the service of this home was stopped and is not "
        + "running: run commline install\(home) again to start it"
    case .afterTokenReplaced(let file, let cause):
      if case .serviceNotReady = cause {
        return "the owner token was replaced and is in \(file); \(cause.message(naming: home))"
      }
      return "the owner token was replaced and is in \(file), but the service could not be "
        + "started: \(cause.message(naming: home)); run commline install\(home) to start it"
    }
  }
}

public struct InstallReport: Equatable, Sendable, CustomStringConvertible {
  public let upgraded: Bool
  public let ownerTokenIssued: Bool
  public let ownerTokenPath: String
  public let storeFolder: String
  public let binFolder: String
  public let home: String
  public let socketPath: String
  /// Nil when the installed `commline` ran the install: the mail programs stay as they are.
  public let mail: MailInstallReport?

  public var description: String {
    "installed in \(binFolder); store \(storeFolder); owner token file \(ownerTokenPath)"
  }
}

/// Installs the service for the account that runs it: the programs, the store, the LaunchAgent and
/// the owner credential. Running it again is an upgrade: the programs and the plist are replaced,
/// the database and the owner credential are kept.
public struct Installer {
  /// How long to wait for the service to answer after it was loaded.
  public static let readinessSeconds: TimeInterval = 15
  /// The resource bundles of this package are named after it.
  private static let bundlePrefix = "CommunicationLine_"

  private let layout: HostLayout
  private let executableFolder: URL
  private let userID: UInt32
  private let launchd: any LaunchdControl
  private let readiness: any ServiceReadiness
  private let connect: (String) -> any ServiceConnection
  private let readinessSeconds: TimeInterval
  private let mailFiles: any MailFiles
  private let tools: any CommandRunning
  private let now: @Sendable () -> Date

  public init(
    layout: HostLayout, executableFolder: URL, userID: UInt32, launchd: any LaunchdControl,
    readiness: any ServiceReadiness, connect: @escaping (String) -> any ServiceConnection,
    readinessSeconds: TimeInterval = Installer.readinessSeconds,
    mailFiles: any MailFiles = HostMailFiles(), tools: any CommandRunning = ProcessRunner(),
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.layout = layout
    self.executableFolder = executableFolder
    self.userID = userID
    self.launchd = launchd
    self.readiness = readiness
    self.connect = connect
    self.readinessSeconds = readinessSeconds
    self.mailFiles = mailFiles
    self.tools = tools
    self.now = now
  }

  /// Places the five mail programs and their manifest. No store, no token, no launch agent, and
  /// nothing is asked of launchd.
  public func installMailPrograms() throws -> MailInstallReport {
    guard userID != 0 else { throw InstallError.refusedAsRoot }
    return try placeMail(try preparedMail(), serviceInstalled: false)
  }

  public func install() throws -> InstallReport {
    guard userID != 0 else { throw InstallError.refusedAsRoot }
    let programs = try sourcePrograms()
    // Checked before the first write and before the service is stopped, so a mail folder this
    // install may not write over leaves the host as it was.
    let mailPlan = runsFromItsInstallFolder ? nil : try preparedMail()
    var stopped = false
    var started = false
    do {
      let commandFiles = try keptCommandFiles()
      let upgraded = FileManager.default.fileExists(atPath: layout.manifestURL.path)
      let bundles = try resourceBundles()
      // Before the first write: another home's service refuses the install.
      stopped = try HomeService(layout: layout, userID: userID, launchd: launchd).unloadIfLoaded()
      try prepareProgramFolders()
      // Listed before anything is copied, so that an install which fails half way can be undone.
      try writeManifest(folders: bundles.map(\.target.path), commandFiles: commandFiles)
      try prepareStore()
      try placeResourceBundles(bundles)
      try place(programs)
      try writePlist()
      try startService()
      started = true
      let issued = try provideOwnerToken()
      let mailReport = try mailPlan.map { try placeMail($0, serviceInstalled: true) }
      // Last: waking is optional, and its failure must not hold back the rest of an upgrade.
      try restartStarter()
      return InstallReport(
        upgraded: upgraded, ownerTokenIssued: issued, ownerTokenPath: layout.ownerTokenURL.path,
        storeFolder: layout.storeFolder.path, binFolder: layout.binFolder.path,
        home: layout.home.path, socketPath: layout.socketURL.path, mail: mailReport)
    } catch let error as OtherHomeService {
      throw error
    } catch {
      let failure = (error as? InstallError) ?? InstallError.filesystem("\(error)")
      // Once the service answers, or once its own message says it is not running, nothing is added.
      if case .serviceNotStarted = failure { throw failure }
      throw stopped && !started ? InstallError.serviceStopped(failure) : failure
    }
  }

  /// The messages of commline tell its user to run `commline install` again. The installed one
  /// has no mail programs beside it, and the service must still be repairable with it.
  private var runsFromItsInstallFolder: Bool {
    executableFolder.resolvingSymlinksInPath().path
      == layout.binFolder.resolvingSymlinksInPath().path
  }

  private var mail: MailInstall {
    MailInstall(
      layout: MailLayout(home: layout.home), executableFolder: executableFolder, files: mailFiles,
      tools: tools, now: now)
  }

  private func preparedMail() throws -> MailInstall.Plan {
    do {
      return try mail.plan()
    } catch let error as InstallError {
      throw error
    } catch {
      throw InstallError.mailRefused("the mail folder could not be checked: \(error)")
    }
  }

  /// Past the checks, a failure leaves a part of the mail programs placed, which the next run
  /// finishes.
  private func placeMail(_ plan: MailInstall.Plan, serviceInstalled: Bool) throws
    -> MailInstallReport
  {
    do {
      return try mail.apply(plan)
    } catch {
      throw InstallError.mailIncomplete(
        reason: "\(error)", serviceInstalled: serviceInstalled,
        mailFolder: plan.handMade == nil ? nil : MailLayout(home: layout.home).folder.path)
    }
  }

  /// A starter that runs still runs the program this install replaced. One that nobody switched
  /// on has no plist and stays away.
  private func restartStarter() throws {
    let job = StarterJob(home: layout.home, userID: userID, launchd: launchd)
    guard job.hasPlist else { return }
    try job.unload()
    try job.load()
  }

  private func startService() throws {
    do {
      try launchd.bootstrap(plist: layout.plistURL, userID: userID)
    } catch InstallError.launchd(let reason) {
      throw InstallError.serviceNotStarted(
        target: "gui/\(userID)/\(HostLayout.launchAgentLabel)", plist: layout.plistURL.path,
        reason: reason)
    }
  }

  // MARK: - Steps

  private func sourcePrograms() throws -> [(name: String, source: URL)] {
    let names = [
      HostLayout.clientName, HostLayout.serviceName, HostLayout.starterName,
      HostLayout.agentEntryName,
    ]
    return try names.map { name in
      let source = executableFolder.appendingPathComponent(name)
      guard isFile(source) else {
        throw InstallError.missingExecutable(name)
      }
      return (name, source)
    }
  }

  private func isFile(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
      && !isDirectory.boolValue
  }

  private func prepareProgramFolders() throws {
    try HostFiles.makeFolder(layout.supportFolder, mode: 0o700)
    try HostFiles.makeFolder(layout.binFolder, mode: 0o755)
  }

  private func prepareStore() throws {
    try StoreFolder.prepare(layout.storeFolder, waitingUpTo: 5000)
    let store = try SQLiteStore.open(
      at: layout.databaseURL, busyTimeoutMilliseconds: 5000, migrations: SchemaMigrations.all)
    store.close()
    try HostFiles.ensureFile(at: layout.logURL, mode: 0o600)
    try FileManager.default.createDirectory(
      at: layout.launchAgentsFolder, withIntermediateDirectories: true)
  }

  private func place(_ programs: [(name: String, source: URL)]) throws {
    for program in programs {
      let data = try Data(contentsOf: program.source)
      try HostFiles.replace(
        data, at: layout.binFolder.appendingPathComponent(program.name), mode: 0o755)
    }
  }

  /// The service reads its defaults from a resource bundle that sits next to the program, so the
  /// bundles of this package travel with it.
  private func resourceBundles() throws -> [(source: URL, target: URL)] {
    let found = try FileManager.default.contentsOfDirectory(
      at: executableFolder, includingPropertiesForKeys: [.isDirectoryKey]
    ).filter {
      $0.lastPathComponent.hasPrefix(Self.bundlePrefix) && $0.pathExtension == "bundle"
        && !isFile($0)
    }
    return found.map { source in
      (source, layout.binFolder.appendingPathComponent(source.lastPathComponent))
    }
  }

  private func placeResourceBundles(_ bundles: [(source: URL, target: URL)]) throws {
    for bundle in bundles { try HostFiles.replaceFolder(from: bundle.source, to: bundle.target) }
  }

  private func writePlist() throws {
    try HostFiles.replace(
      try LaunchAgentPlist.data(layout: layout), at: layout.plistURL, mode: 0o644)
  }

  /// The mail commands that `agent add` listed in an earlier manifest stay listed, so that an
  /// upgrade does not make uninstall forget them. No manifest means a first install; a manifest
  /// that cannot be read stops the install, because writing a new one would drop those entries.
  private func keptCommandFiles() throws -> [String] {
    guard FileManager.default.fileExists(atPath: layout.manifestURL.path) else { return [] }
    let earlier: Manifest
    do {
      earlier = try Manifest.read(from: layout.manifestURL)
    } catch {
      throw InstallError.filesystem(
        "the manifest \(layout.manifestURL.path) cannot be read, so the install stopped "
          + "before changing anything: \(error)")
    }
    let policy = ManifestPolicy(layout: layout)
    return earlier.files.filter { policy.isCommandFile($0) }
  }

  private func writeManifest(folders: [String], commandFiles: [String]) throws {
    let manifest = Manifest(
      files: [
        layout.clientBinary.path, layout.serviceBinary.path, layout.plistURL.path,
        layout.manifestURL.path,
      ] + commandFiles, folders: folders,
      registrations: [.launchAgent(label: HostLayout.launchAgentLabel, userID: userID)],
      storeFolder: layout.storeFolder.path)
    try HostFiles.replace(try manifest.encoded(), at: layout.manifestURL, mode: 0o600)
  }

  /// Returns true when a new owner credential was issued.
  private func provideOwnerToken() throws -> Bool {
    // One deadline for the whole start: the wait for the socket, the probe and the credential
    // request all draw on the same time.
    let deadline = Date().addingTimeInterval(readinessSeconds)
    do {
      try readiness.waitUntilAnswering(
        socket: layout.socketURL, within: max(0, deadline.timeIntervalSinceNow))
    } catch {
      throw InstallError.serviceNotReady("\(error); see \(layout.logURL.path)")
    }
    if FileManager.default.fileExists(atPath: layout.ownerTokenURL.path) { return false }
    let response: WireResponse
    do {
      response = try connect(layout.socketURL.path).exchange(
        WireRequest(token: nil, operation: "owner.credential"), deadline: deadline)
    } catch {
      throw InstallError.serviceNotReady("\(error); see \(layout.logURL.path)")
    }
    guard response.isSuccess, case .object(let fields)? = response.result,
      case .string(let token)? = fields["token"]
    else { throw InstallError.ownerCredentialUnavailable }
    do {
      try HostFiles.createExclusively(
        Data((token + "\n").utf8), at: layout.ownerTokenURL, mode: 0o600)
    } catch {
      throw InstallError.ownerTokenNotWritten("\(error)")
    }
    return true
  }
}
