import CommunicationLineDomain
import CommunicationLineService
import Darwin
import Foundation
import Testing

typealias Principal = (id: String, token: String)

/// A real `commline-service` on a temporary store, driven through real `commline` processes.
final class EndToEndWorld: @unchecked Sendable {
  let store = ShortFolder()
  private let secrets = ShortFolder()
  private let commline: URL
  private let serviceExecutable: URL
  private var service: Child?
  private var inProcessService: ServiceHost?
  private let clock: EndToEndClock?
  private var ownerToken = ""
  private var fileCounter = 0
  private let lock = NSLock()

  /// With a `clock` the service runs inside the test process on that clock, which the test moves;
  /// the commands are still separate processes talking to it over the socket.
  init(clock: EndToEndClock? = nil) throws {
    self.clock = clock
    commline = try builtExecutable("commline")
    serviceExecutable = try builtExecutable("commline-service")
    try FileManager.default.createDirectory(
      at: secrets.url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try startServiceBlocking()
    ownerToken = try issuedTokenBlocking(["owner", "init"])
  }

  /// The same as `init`, off the concurrency pool: it starts a service and waits for its socket.
  static func make(clock: EndToEndClock? = nil) async throws -> EndToEndWorld {
    try await offPool { try EndToEndWorld(clock: clock) }
  }

  deinit { _ = stopServiceBlocking() }

  var socketPath: String { store.path + "/commline.sock" }

  /// The token of the owner, for a test that runs a command with it under another name.
  var ownerTokenValue: String { ownerToken }

  // MARK: - Service

  private func startServiceBlocking() throws {
    if let clock {
      inProcessService = try ServiceHost.start(
        storeFolder: URL(fileURLWithPath: store.path, isDirectory: true), clock: clock)
      return
    }
    let child = try Child(serviceExecutable, [store.path])
    service = child
    let deadline = Date().addingTimeInterval(hangGuard)
    while !socketAccepts(socketPath) {
      if !child.isRunning { throw ProcessError.didNotStart(child.standardError) }
      guard Date() < deadline else { throw ProcessError.didNotStart("no socket") }
      pause(milliseconds: 20)
    }
  }

  /// SIGTERM, then the exit status of the service (nil when it did not stop).
  private func stopServiceBlocking() -> Int32? {
    if let inProcessService {
      self.inProcessService = nil
      inProcessService.stop()
      return 0
    }
    guard let service else { return nil }
    self.service = nil
    service.terminate()
    return service.waitForExit()
  }

  func stopService() async -> Int32? { await offPool { self.stopServiceBlocking() } }

  /// Sends `number` to the service process of this world, such as SIGSTOP to make it silent.
  func signalService(_ number: Int32) {
    if let service { kill(service.identifier, number) }
  }

  func startService() async throws { try await offPool { try self.startServiceBlocking() } }

  /// A second `commline-service` on the same store, not waited for.
  func startSecondInstance() throws -> Child { try Child(serviceExecutable, [store.path]) }

  // MARK: - Commands

  /// Starts `commline` and returns at once. `token` goes through a private token file.
  func spawn(_ arguments: [String], token: String? = nil) throws -> Child {
    var full = ["--store", store.path]
    if let token { full += ["--token-file", tokenFile(holding: token)] }
    return try Child(commline, full + arguments)
  }

  private func runBlocking(_ arguments: [String], token: String? = nil) throws
    -> (status: Int32, out: String, err: String)
  {
    let child = try spawn(arguments, token: token)
    guard let status = child.waitForExit() else {
      child.terminate()
      throw ProcessError.didNotStart("commline \(arguments) did not finish")
    }
    return (status, child.standardOutput.trimmingCharacters(in: .newlines), child.standardError)
  }

  func run(_ arguments: [String], token: String? = nil) async throws
    -> (status: Int32, out: String, err: String)
  {
    try await offPool { try self.runBlocking(arguments, token: token) }
  }

  /// Runs a command that issues a credential and reads the token from the file it was told to
  /// write: the command prints only the path.
  private func issuedTokenBlocking(_ arguments: [String], token: String? = nil) throws -> String {
    lock.lock()
    fileCounter += 1
    let path = secrets.path + "/issued-\(fileCounter)"
    lock.unlock()
    let result = try require(
      runBlocking(arguments + ["--token-out", path], token: token), "\(arguments)")
    #expect(
      result.out == "token file: \(path)", "only the path is printed: \(result.out)")
    return try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .newlines)
  }

  func issuedToken(_ arguments: [String], token: String? = nil) async throws -> String {
    try await offPool { try self.issuedTokenBlocking(arguments, token: token) }
  }

  /// A token issued by the owner, as the command prints it into a file.
  private func issuedAsOwnerBlocking(_ arguments: [String]) throws -> String {
    try issuedTokenBlocking(arguments, token: ownerToken)
  }

  func issuedAsOwner(_ arguments: [String]) async throws -> String {
    try await offPool { try self.issuedAsOwnerBlocking(arguments) }
  }

  func asOwner(_ arguments: [String]) async throws
    -> (status: Int32, out: String, err: String)
  {
    try await offPool { try self.asOwnerBlocking(arguments) }
  }

  private func asOwnerBlocking(_ arguments: [String]) throws -> (
    status: Int32, out: String, err: String
  ) {
    try runBlocking(arguments, token: ownerToken)
  }

  func tokenFile(holding token: String) -> String {
    lock.lock()
    fileCounter += 1
    let path = secrets.path + "/token-\(fileCounter)"
    lock.unlock()
    FileManager.default.createFile(
      atPath: path, contents: Data((token + "\n").utf8), attributes: [.posixPermissions: 0o600])
    return path
  }

  private func enrolBlocking(family: String, name: String, role: String = "agent") throws
    -> Principal
  {
    let created = try require(
      asOwnerBlocking(["principal", "create", "--family", family, "--role", role, "--name", name]),
      "principal create")
    let id = String(created.out.split(separator: "\t").first ?? "")
    return (id, try issuedTokenBlocking(["credential", "issue", id], token: ownerToken))
  }

  func enrol(family: String, name: String, role: String = "agent") async throws -> Principal {
    try await offPool { try self.enrolBlocking(family: family, name: name, role: role) }
  }

  func send(from sender: Principal, to recipient: Principal, subject: String) async throws
    -> String
  {
    try await offPool { try self.sendBlocking(from: sender, to: recipient, subject: subject) }
  }

  func inboxIDs(of principal: Principal) async throws -> [String] {
    try await offPool { try self.inboxIDsBlocking(of: principal) }
  }

  private func sendBlocking(from sender: Principal, to recipient: Principal, subject: String) throws
    -> String
  {
    try require(
      runBlocking(
        ["send", "--to", recipient.id, "--subject", subject, "--body", "body of \(subject)"],
        token: sender.token), "send \(subject)"
    ).out
  }

  private func inboxIDsBlocking(of principal: Principal) throws -> [String] {
    let result = try require(runBlocking(["inbox"], token: principal.token), "inbox")
    return result.out.split(separator: "\n").filter { !$0.hasPrefix("next:") }
      .map { String($0.split(separator: "\t").first ?? "") }
  }

  /// The `principal list` line of every principal, by id: the fields after the id.
  func principalLines(family: String? = nil) async throws -> [String: [String]] {
    var arguments = ["principal", "list"]
    if let family { arguments += ["--family", family] }
    return principalFields(in: try require(await asOwner(arguments), "principal list").out)
  }

  /// Returns once each of `principals` shows as listening: its wait is then parked in the service.
  /// The service gives no notification across processes, so the list is read again until it says
  /// so; a waiter that never parks is ended by the time limit of the suite.
  func waitUntilListening(_ principals: Principal...) async throws {
    while true {
      let lines = try await principalLines()
      if principals.allSatisfy({ isListening(lines[$0.id]) }) { return }
      try await Task.sleep(for: .milliseconds(50))
    }
  }

  @discardableResult
  func require(_ result: (status: Int32, out: String, err: String), _ what: String) throws
    -> (status: Int32, out: String, err: String)
  {
    guard result.status == 0 else {
      throw ProcessError.didNotStart("\(what) exited \(result.status): \(result.err)")
    }
    return result
  }
}

func principalFields(in listing: String) -> [String: [String]] {
  var byID: [String: [String]] = [:]
  for line in listing.split(separator: "\n") {
    let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    byID[fields[0]] = Array(fields.dropFirst())
  }
  return byID
}

func isListening(_ fields: [String]?) -> Bool {
  fields?.last?.hasPrefix("listening since ") == true
}

/// A clock the test moves by hand, for a service that runs inside the test process.
final class EndToEndClock: WallClock, @unchecked Sendable {
  private let lock = NSLock()
  private var instant = Date(timeIntervalSince1970: 1_800_000_000)

  func now() -> Date { lock.withLock { instant } }

  func advance(seconds: TimeInterval) {
    lock.withLock { instant = instant.addingTimeInterval(seconds) }
  }
}
