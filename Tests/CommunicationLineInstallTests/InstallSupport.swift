import Testing
import CommunicationLineInstall
import CommunicationLineWire
import Darwin
import Foundation

/// A throwaway home folder under /tmp. Socket paths are limited to about a hundred bytes, which the
/// usual per-test temporary folders exceed.
final class TemporaryHome {
  let url: URL

  init() throws {
    url = URL(
      fileURLWithPath: "/tmp/cli-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: url)
  }

  func mode(of target: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
    return try #require(attributes[.posixPermissions] as? Int)
  }
}

/// Remembers what was asked of launchd and what the host looked like at that moment.
final class RecordingLaunchd: LaunchdControl, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [String] = []
  private var job: LoadedJob?
  private var printFailure: InstallError?
  private var bootstrapFailures: [InstallError] = []
  private let observe: @Sendable () -> String

  var calls: [String] { lock.withLock { recorded } }
  var loaded: Bool { lock.withLock { job != nil } }

  init(observe: @escaping @Sendable () -> String = { "" }) { self.observe = observe }

  /// A job that is already loaded when the test begins, for example one of another home.
  func holds(_ loadedJob: LoadedJob) { lock.withLock { job = loadedJob } }

  /// From now on the question which job is loaded gets no readable answer.
  func failsToAnswer(_ failure: InstallError) { lock.withLock { printFailure = failure } }

  /// The next calls of `bootstrap` fail with these errors, one each, in this order; later ones work.
  func failsToBootstrap(_ failures: [InstallError]) {
    lock.withLock { bootstrapFailures = failures }
  }

  func loadedJob(label: String, userID: UInt32) throws -> LoadedJob? {
    try lock.withLock {
      if let printFailure { throw printFailure }
      return job
    }
  }

  func bootstrap(plist: URL, userID: UInt32) throws {
    let failure = lock.withLock {
      bootstrapFailures.isEmpty ? nil : bootstrapFailures.removeFirst()
    }
    if let failure { throw failure }
    let loadedJob = try LoadedJob(plist: plist)
    lock.withLock {
      recorded.append("bootstrap uid=\(userID) \(plist.lastPathComponent) \(observe())")
      job = loadedJob
    }
  }

  func bootout(label: String, userID: UInt32) throws {
    lock.withLock {
      recorded.append("bootout uid=\(userID) \(label)")
      job = nil
    }
  }
}

extension LoadedJob {
  /// The job launchd would hold after loading `plist`.
  init(plist: URL) throws {
    let contents = try PropertyListSerialization.propertyList(
      from: Data(contentsOf: plist), format: nil)
    let fields = try #require(contents as? [String: Any], "the plist is a dictionary")
    let arguments = try #require(fields["ProgramArguments"] as? [String], "it names a program")
    self.init(plistPath: plist.path, programPath: try #require(arguments.first, "a program"))
  }
}

struct AlwaysReady: ServiceReadiness {
  func waitUntilAnswering(socket: URL, within seconds: TimeInterval) throws {}
}

struct NeverReady: ServiceReadiness {
  struct NotAnswering: Error {}
  func waitUntilAnswering(socket: URL, within seconds: TimeInterval) throws {
    throw NotAnswering()
  }
}

/// A service that issues one owner credential and then refuses to issue another.
final class FakeOwnerService: ServiceConnection, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [WireRequest] = []
  private let token: String

  var requests: [WireRequest] { lock.withLock { recorded } }

  init(token: String = "owner-token-0123456789-abcdefghijklmnopqrstuvwxyz") { self.token = token }

  func exchange(_ request: WireRequest) throws -> WireResponse {
    let first = lock.withLock { () -> Bool in
      recorded.append(request)
      return recorded.count == 1
    }
    if first { return .success(.object(["token": .string(token)])) }
    return .failure(code: .ownerRequired, message: "the owner token is required")
  }
}

/// The five mail programs a full install expects next to "commline".
func writeFakeMailPrograms(in folder: URL) throws {
  for name in ["agent-mail", "mail-settings", "mail-flip", "mail-status", "mail-retire"] {
    try Data("binary \(name)".utf8).write(to: folder.appendingPathComponent(name))
  }
}
