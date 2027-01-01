import Foundation

public struct HarnessError: Error, CustomStringConvertible {
  public let description: String
}

/// A real commline service in a temporary store, socket and home. It runs copies of the programs
/// this package builds; it never touches the installed service, store, socket or LaunchAgent.
public final class CommlineTestService: @unchecked Sendable {
  public struct Agent: Sendable {
    public let name: String
    public let principalID: String
    public let tokenFile: String
  }

  public let root: String
  public var store: String { "\(root)/store" }
  public var commlineBinary: String { "\(root)/bin/commline" }
  private var ownerToken: String { "\(root)/owner.token" }
  private var process: Process?

  private static let programNames = ["commline", "commline-service", "commline-starter"]

  private static let fix =
    "Build them with `swift build --product commline --product commline-service`; a plain `swift test` builds them too."

  /// The folder that holds the programs this package built: the folder of the test bundle the
  /// runner was started with, because a package build puts the programs beside the bundle.
  public static func builtProgramsDirectory() throws -> String {
    let candidates = CommandLine.arguments + Bundle.allBundles.map(\.bundlePath)
    for argument in candidates where argument.contains(".xctest") {
      var url = URL(fileURLWithPath: argument)
      while url.pathExtension != "xctest", url.path != "/" { url.deleteLastPathComponent() }
      let folder = url.deletingLastPathComponent().path
      let manager = FileManager.default
      if programNames.allSatisfy({ manager.isExecutableFile(atPath: "\(folder)/\($0)") }) {
        return folder
      }
    }
    throw HarnessError(
      description: "commline and commline-service were not found beside the test bundle. \(fix)")
  }

  /// Finds the programs this package built, copies them, starts a service and makes the owner. A
  /// missing or unusable build is an error that names the fix, never a skip.
  public static func start() async throws -> CommlineTestService {
    try await OffPool.run { try startBlocking() }
  }

  private static func startBlocking() throws -> CommlineTestService {
    let directory = try builtProgramsDirectory()
    try checkBinaries(in: directory)
    sweepStaleServices()
    let suffix = UUID().uuidString.prefix(8).lowercased()
    let service = CommlineTestService(root: "/tmp/am-\(suffix)")
    let manager = FileManager.default
    // Without intermediate folders: an existing folder of that name is an error, and the folder
    // is private from the start.
    try manager.createDirectory(
      atPath: service.root, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    for sub in ["bin", "home", "agents"] {
      try manager.createDirectory(
        atPath: "\(service.root)/\(sub)", withIntermediateDirectories: true)
    }
    try manager.createDirectory(
      atPath: service.store, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    // The service needs the resource bundles that sit beside it; the rest of a build folder
    // (modules, test bundles, objects) is not copied.
    let resourceBundles = try manager.contentsOfDirectory(atPath: directory)
      .filter { $0.hasSuffix(".bundle") }.sorted()
    for name in programNames + resourceBundles {
      try manager.copyItem(atPath: "\(directory)/\(name)", toPath: "\(service.root)/bin/\(name)")
    }
    try "\(getpid())\n".write(
      toFile: "\(service.root)/owner.pid", atomically: true, encoding: .utf8)
    try service.launch()
    try service.initOwner()
    return service
  }

  /// Stops the services and removes the folders of earlier runs that no longer exist: a run that
  /// was killed never releases its test objects, so nothing else would. A folder is touched only
  /// when the process that made it (`owner.pid`) is gone, and the service is stopped only when
  /// its command line still names that folder's own `commline-service`.
  public static func sweepStaleServices(in parent: String = "/tmp") {
    let manager = FileManager.default
    let names: [String]
    do {
      names = try manager.contentsOfDirectory(atPath: parent)
    } catch {
      note("cannot list \(parent), so no stale service is stopped: \(error)")
      return
    }
    for name in names where name.hasPrefix("am-") {
      let folder = "\(parent)/\(name)"
      // Only a real folder of this user: a link, or another user's folder, is never read.
      var info = stat()
      guard lstat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid()
      else { continue }
      let owner: pid_t?
      let running: pid_t?
      do {
        owner = try pid(in: "\(folder)/owner.pid")
        running = try pid(in: "\(folder)/service.pid")
      } catch {
        note("\(folder) is left alone: \(error)")
        continue
      }
      guard let owner, !isAlive(owner) else { continue }
      if let service = running, isAlive(service) {
        let line: (status: Int32, stdout: String, stderr: String)
        do {
          line = try execute("/bin/ps", ["-o", "command=", "-p", "\(service)"], environment: [:])
        } catch {
          // The service may still run: the folder stays, so a later run can try again.
          note("cannot tell what process \(service) of \(folder) is (\(error)); left alone")
          continue
        }
        guard line.status == 0 else {
          note("ps failed for process \(service) of \(folder): \(line.stderr); left alone")
          continue
        }
        if line.stdout.contains("\(folder)/bin/commline-service") {
          Foundation.kill(service, SIGKILL)
        }
      }
      remove(folder)
    }
  }

  /// A line on standard error for a problem of the harness that must not pass unseen.
  private static func note(_ text: String) {
    FileHandle.standardError.write(Data("commline test harness: \(text)\n".utf8))
  }

  private static func remove(_ folder: String) {
    do {
      try FileManager.default.removeItem(atPath: folder)
    } catch {
      note("cannot remove \(folder): \(error)")
    }
  }

  /// The process id a file names, or nil when there is no such file. A file that cannot be read or
  /// names no process is an error: nothing may be concluded from it.
  private static func pid(in path: String) throws -> pid_t? {
    let text: String
    do {
      text = try String(contentsOfFile: path, encoding: .utf8)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
    guard let value = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), value > 1 else {
      throw HarnessError(description: "\(path) names no process")
    }
    return value
  }

  private static func isAlive(_ pid: pid_t) -> Bool {
    Foundation.kill(pid, 0) == 0 || errno == EPERM
  }

  public static func checkBinaries(in directory: String) throws {
    let manager = FileManager.default
    for name in programNames where !manager.isExecutableFile(atPath: "\(directory)/\(name)") {
      throw HarnessError(description: "\(directory)/\(name) is missing or not executable. \(fix)")
    }
    let help = try execute("\(directory)/commline", ["send", "--help"], environment: [:])
    guard help.stdout.contains("--mail-id") else {
      throw HarnessError(
        description:
          "\(directory)/commline does not know send --mail-id; it is not this package's build. \(fix)"
      )
    }
  }

  init(root: String) { self.root = root }

  deinit {
    // Only a signal: waiting for the exit belongs to an explicit `await stop()`.
    if let process, process.isRunning { Foundation.kill(process.processIdentifier, SIGKILL) }
    Self.remove(root)
  }

  public func addAgent(family: String, name: String) async throws -> Agent {
    try await OffPool.run { try self.addAgentBlocking(family: family, name: name) }
  }

  private func addAgentBlocking(family: String, name: String) throws -> Agent {
    let created = try runBlocking([
      "principal", "create", "--family", family, "--role", "agent", "--name", name, "--json",
    ])
    guard created.status == 0, let id = Self.principalID(in: created.stdout) else {
      throw HarnessError(
        description: "principal create failed: \(created.stderr) \(created.stdout)")
    }
    let tokenFile = "\(root)/agents/\(name).token"
    let issued = try runBlocking(["credential", "issue", id, "--token-out", tokenFile])
    guard issued.status == 0 else {
      throw HarnessError(description: "credential issue failed: \(issued.stderr)")
    }
    return Agent(name: name, principalID: id, tokenFile: tokenFile)
  }

  /// Issues the read-only observer token. Only a test store ever gets one from the kit's tests.
  public func issueObserverToken(to path: String? = nil) async throws -> String {
    try await OffPool.run { try self.issueObserverTokenBlocking(to: path) }
  }

  private func issueObserverTokenBlocking(to target: String?) throws -> String {
    let path = target ?? "\(root)/observer.token"
    let issued = try runBlocking(["observer", "issue", "--token-out", path])
    guard issued.status == 0 else {
      throw HarnessError(description: "observer issue failed: \(issued.stderr)")
    }
    return path
  }

  public func disable(_ agent: Agent) async throws {
    try await OffPool.run { try self.disableBlocking(agent) }
  }

  private func disableBlocking(_ agent: Agent) throws {
    let result = try runBlocking(["principal", "disable", agent.principalID])
    guard result.status == 0 else {
      throw HarnessError(description: "principal disable failed: \(result.stderr)")
    }
  }

  public func stop() async {
    await OffPool.blocking { self.stopBlocking() }
  }

  private func stopBlocking() {
    guard let process, process.isRunning else { return }
    process.terminate()
    // A service that keeps a client open can ignore SIGTERM, and `waitUntilExit` has been seen
    // to hang after a kill, so the exit is polled; the wait after SIGKILL is only a hang guard.
    if !waitForExit(process, seconds: 3) {
      Foundation.kill(process.processIdentifier, SIGKILL)
      if !waitForExit(process, seconds: hangGuard) {
        Self.note("the service did not exit after SIGKILL")
      }
    }
  }

  public func kill() async {
    await OffPool.blocking { self.killBlocking() }
  }

  private func killBlocking() {
    guard let process, process.isRunning else { return }
    Foundation.kill(process.processIdentifier, SIGKILL)
    if !waitForExit(process, seconds: hangGuard) {
      Self.note("the service did not exit after SIGKILL")
    }
  }

  private func waitForExit(_ process: Process, seconds: Double) -> Bool {
    Blocking.waitForExit(process, seconds: seconds)
  }

  /// The number of `commline wait` processes of this service's store, listed with `ps`. A list
  /// that cannot be made is an error: an empty one would read as "no waiter".
  public func waitProcessCount(processList: String = "/bin/ps") async throws -> Int {
    let listed = try await OffPool.run {
      try Self.execute(processList, ["-ax", "-o", "command"], environment: [:])
    }
    guard listed.status == 0 else {
      throw HarnessError(
        description: "\(processList) failed with status \(listed.status): \(listed.stderr)")
    }
    return listed.stdout.split(separator: "\n").filter {
      $0.contains(self.store) && $0.contains(" wait")
    }.count
  }

  public func restart() async throws {
    try await OffPool.run {
      self.stopBlocking()
      try self.launch()
    }
  }

  /// Runs the copied `commline` with an agent's token (or the owner's) and returns the outcome.
  @discardableResult
  public func run(_ arguments: [String], as agent: Agent? = nil) async throws -> (
    status: Int32, stdout: String, stderr: String
  ) {
    try await OffPool.run { try self.runBlocking(arguments, as: agent) }
  }

  private func runBlocking(_ arguments: [String], as agent: Agent? = nil) throws -> (
    status: Int32, stdout: String, stderr: String
  ) {
    let token = agent?.tokenFile ?? ownerToken
    return try Self.execute(
      commlineBinary, ["--store", store, "--token-file", token] + arguments, environment: [:])
  }

  // MARK: - Private

  private func launch() throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "\(root)/bin/commline-service")
    child.arguments = [store]
    child.environment = ["HOME": "\(root)/home", "PATH": "/usr/bin:/bin"]
    let log =
      FileHandle(forWritingAtPath: "\(root)/service.log")
      ?? {
        FileManager.default.createFile(atPath: "\(root)/service.log", contents: nil)
        return FileHandle(forWritingAtPath: "\(root)/service.log") ?? FileHandle.nullDevice
      }()
    // A restart appends to the log of the run before; a line says where this run starts.
    log.seekToEndOfFile()
    log.write(Data("--- service start ---\n".utf8))
    child.standardOutput = log
    child.standardError = log
    try child.run()
    process = child
    try "\(child.processIdentifier)\n".write(
      toFile: "\(root)/service.pid", atomically: true, encoding: .utf8)
    let deadline = Date().addingTimeInterval(hangGuard)
    while !Blocking.socketAccepts("\(store)/commline.sock") {
      guard child.isRunning, Date() < deadline else {
        throw HarnessError(
          description: "the test commline service did not start; see \(root)/service.log")
      }
      Blocking.pause(milliseconds: 50)
    }
  }

  private func initOwner() throws {
    guard !FileManager.default.fileExists(atPath: ownerToken) else { return }
    let deadline = Date().addingTimeInterval(hangGuard)
    while true {
      let result = try Self.execute(
        commlineBinary, ["--store", store, "owner", "init", "--token-out", ownerToken],
        environment: [:])
      if result.status == 0 { return }
      guard Date() < deadline else {
        throw HarnessError(description: "owner init failed: \(result.stderr)")
      }
      Blocking.pause(milliseconds: 100)
    }
  }

  private static func principalID(in text: String) -> String? {
    guard let data = text.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    if let id = object["id"] as? String { return id }
    return (object["result"] as? [String: Any])?["id"] as? String
  }

  private static func execute(
    _ executable: String, _ arguments: [String], environment: [String: String]
  ) throws -> (status: Int32, stdout: String, stderr: String) {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: executable)
    child.arguments = arguments
    // A HOME that is not the account's: a program that looks there finds nothing of the user's.
    child.environment = ["PATH": "/usr/bin:/bin", "HOME": "/var/empty"].merging(environment) { $1 }
    let out = Pipe()
    let err = Pipe()
    child.standardOutput = out
    child.standardError = err
    child.standardInput = FileHandle.nullDevice
    try child.run()
    let (outData, errData) = Blocking.collect(child, out: out, err: err)
    if child.terminationReason == .uncaughtSignal {
      throw HarnessError(
        description: "\(executable) was ended by signal \(child.terminationStatus)")
    }
    return (
      child.terminationStatus, String(decoding: outData, as: UTF8.self),
      String(decoding: errData, as: UTF8.self)
    )
  }
}
