import CommunicationLineInstall
import CommunicationLineWire
import Foundation

/// Plays launchd for a test: loading the plist starts the installed service as a child process,
/// the way launchd would, and unloading stops it. With `startsService` off the load does nothing,
/// which is what a broken registration looks like.
final class ProcessLaunchd: LaunchdControl, @unchecked Sendable {
  private let lock = NSLock()
  private let startsService: Bool
  private var job: LoadedJob?
  private var child: Child?
  private var recorded: [String] = []

  var calls: [String] { lock.withLock { recorded } }

  init(startsService: Bool = true) { self.startsService = startsService }

  deinit { stop() }

  func loadedJob(label: String, userID: UInt32) throws -> LoadedJob? { lock.withLock { job } }

  func bootstrap(plist: URL, userID: UInt32) throws {
    // A second bootstrap without a bootout would otherwise leave the first child running.
    stop()
    let contents = try PropertyListSerialization.propertyList(
      from: Data(contentsOf: plist), format: nil)
    guard let fields = contents as? [String: Any],
      let arguments = fields["ProgramArguments"] as? [String], let program = arguments.first
    else { throw ProcessError.didNotStart("the plist has no ProgramArguments") }
    lock.lock()
    defer { lock.unlock() }
    recorded.append("bootstrap")
    job = LoadedJob(plistPath: plist.path, programPath: program)
    guard startsService else { return }
    let started = try Child(URL(fileURLWithPath: program), Array(arguments.dropFirst()))
    LeftServices.shared.add(started.process.processIdentifier, program: program)
    child = started
  }

  func bootout(label: String, userID: UInt32) throws {
    lock.withLock {
      recorded.append("bootout")
      job = nil
    }
    stop()
  }

  /// The account already runs the commline of some other home.
  func holdsAnotherHome() {
    lock.withLock {
      job = LoadedJob(plistPath: "/elsewhere/service.plist", programPath: "/elsewhere/service")
    }
  }

  /// Ends the service this job started, if one runs.
  func stopService() { stop() }

  private func stop() {
    let running = lock.withLock { () -> Child? in
      defer { child = nil }
      return child
    }
    running?.terminate()
    if let running, running.waitForExit() != nil {
      LeftServices.shared.remove(running.process.processIdentifier)
    }
  }
}

/// The real socket readiness, with the limit of each wait recorded.
final class TimedReadiness: ServiceReadiness, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [TimeInterval] = []
  var requests: [TimeInterval] { lock.withLock { recorded } }

  func waitUntilAnswering(socket: URL, within seconds: TimeInterval) throws {
    lock.withLock { recorded.append(seconds) }
    try SocketReadiness().waitUntilAnswering(socket: socket, within: seconds)
  }
}

/// A temporary home with the built programs to install from, and the real installer on it.
final class InstalledWorld: @unchecked Sendable {
  let home = ShortFolder()
  let layout: HostLayout
  let launchd: ProcessLaunchd
  private let programs: URL
  private let readinessSeconds: TimeInterval

  init(
    startsService: Bool = true, readinessSeconds: TimeInterval = hangGuard,
    subfolder: String = ""
  ) throws {
    let root = subfolder.isEmpty ? home.url : home.url.appendingPathComponent(subfolder)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    layout = HostLayout(home: root)
    launchd = ProcessLaunchd(startsService: startsService)
    programs = try builtExecutable("commline").deletingLastPathComponent()
    self.readinessSeconds = readinessSeconds
  }

  /// The service runs from inside `home`. Stored properties go away in declaration order after this
  /// body, so without this the folder would be removed under a running service, the removal would
  /// fail and the home would stay in the temporary folder for good.
  deinit { launchd.stopService() }

  /// Ends the service and removes the home now, and says why when it cannot.
  func dispose() throws {
    launchd.stopService()
    try FileManager.default.removeItem(at: home.url)
  }

  /// The time `waitUntilAnswering` of the installer took, so a test can bound the wait itself and
  /// not the folder set-up, the registration and the pool queue around it.
  let readinessWait = TimedReadiness()

  private let connect: (String) -> any ServiceConnection = {
    SocketServiceConnection(socketPath: $0)
  }

  private func installBlocking() throws -> InstallReport {
    try Installer(
      layout: layout, executableFolder: programs, userID: 501, launchd: launchd,
      readiness: readinessWait, connect: connect, readinessSeconds: readinessSeconds
    ).install()
  }

  func install() async throws -> InstallReport { try await offPool { try self.installBlocking() } }

  func recoverOwner() async throws -> OwnerRecoveryReport {
    try await offPool { try self.recoverOwnerBlocking() }
  }

  func uninstall(deleteData: Bool) async throws -> UninstallReport {
    try await offPool { try self.uninstallBlocking(deleteData: deleteData) }
  }

  private func recoverOwnerBlocking() throws -> OwnerRecoveryReport {
    try OwnerRecovery(
      layout: layout, userID: 501, launchd: launchd, readiness: SocketReadiness(),
      readinessSeconds: readinessSeconds
    ).recover()
  }

  private func uninstallBlocking(deleteData: Bool) throws -> UninstallReport {
    try Uninstaller(
      layout: layout, userID: 501, launchd: launchd, pendingMail: StorePendingMailCounter()
    ).uninstall(deleteData: deleteData)
  }

  private func addAgentBlocking(family: String, name: String, client: AgentClient? = nil) throws
    -> AgentSetupReport
  {
    let ownerToken = try String(contentsOf: layout.ownerTokenURL, encoding: .utf8)
      .trimmingCharacters(in: .newlines)
    return try AgentSetup(
      layout: layout, storeFolder: layout.storeFolder,
      manifest: FileManifestListing(manifestURL: layout.manifestURL), connect: connect
    ).add(
      AgentRequest(family: family, role: "agent", name: name, client: client),
      ownerToken: ownerToken)
  }

  func addAgent(family: String, name: String, client: AgentClient? = nil) async throws
    -> AgentSetupReport
  {
    try await offPool { try self.addAgentBlocking(family: family, name: name, client: client) }
  }

  func run(_ arguments: [String], tokenFile: String) async throws
    -> (status: Int32, out: String, err: String)
  {
    try await offPool { try self.runBlocking(arguments, tokenFile: tokenFile) }
  }

  func inboxIDs(tokenFile: String) async throws -> [String] {
    try await offPool { try self.inboxIDsBlocking(tokenFile: tokenFile) }
  }

  /// Starts the installed `commline` with a token file, and returns at once.
  func spawn(_ arguments: [String], tokenFile: String) throws -> Child {
    try Child(
      layout.clientBinary,
      ["--store", layout.storeFolder.path, "--token-file", tokenFile] + arguments)
  }

  private func runBlocking(_ arguments: [String], tokenFile: String) throws
    -> (status: Int32, out: String, err: String)
  {
    let child = try spawn(arguments, tokenFile: tokenFile)
    guard let status = child.waitForExit() else {
      child.terminate()
      throw ProcessError.didNotStart("commline \(arguments) did not finish")
    }
    return (status, child.standardOutput.trimmingCharacters(in: .newlines), child.standardError)
  }

  private func inboxIDsBlocking(tokenFile: String) throws -> [String] {
    let result = try runBlocking(["inbox"], tokenFile: tokenFile)
    // A failed command prints nothing, which would read as an empty inbox.
    guard result.status == 0 else {
      throw ProcessError.didNotStart("inbox exited \(result.status): \(result.err)")
    }
    return result.out.split(separator: "\n").filter { !$0.hasPrefix("next:") }
      .map { String($0.split(separator: "\t").first ?? "") }
  }

  /// Every file and symbolic link under the home folder that is not inside the store.
  func filesOutsideTheStore() -> [String] {
    let store = layout.storeFolder.standardizedFileURL.path
    let walker = FileManager.default.enumerator(
      at: home.url, includingPropertiesForKeys: [.isDirectoryKey])
    var found: [String] = []
    while let url = walker?.nextObject() as? URL {
      let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
      if !isFolder && !url.standardizedFileURL.path.hasPrefix(store + "/") {
        found.append(url.path)
      }
    }
    return found
  }
}

/// The services this test process started and has not stopped. When the process ends with one still
/// running, it is stopped, named, and the run fails: a test or a helper let go of its home too late.
final class LeftServices: @unchecked Sendable {
  static let shared = LeftServices()
  private let lock = NSLock()
  private var running: [pid_t: String] = [:]

  private init() {
    atexit { LeftServices.shared.endTheRun() }
  }

  func add(_ identifier: pid_t, program: String) { lock.withLock { running[identifier] = program } }

  func remove(_ identifier: pid_t) { lock.withLock { running[identifier] = nil } }

  private func endTheRun() {
    let left = lock.withLock { running }
    guard !left.isEmpty else { return }
    for (identifier, program) in left {
      kill(identifier, SIGKILL)
      FileHandle.standardError.write(Data("LEFT RUNNING after the tests: \(program)\n".utf8))
      // The test home the program sits in: `/tmp/<name>`.
      let home = NSString.path(
        withComponents: Array((program as NSString).pathComponents.prefix(3)))
      do { try FileManager.default.removeItem(atPath: home) } catch {
        FileHandle.standardError.write(Data("could not remove \(home): \(error)\n".utf8))
      }
    }
    _exit(1)
  }
}
