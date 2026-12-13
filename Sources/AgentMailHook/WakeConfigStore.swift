import AgentMailAdapters
import Foundation

/// `wake.json` on disk: read only when nobody but the caller could have written it, and replaced
/// whole under a lock.
public struct WakeConfigStore: Sendable {
  public let path: String
  private let callerID: UInt32

  public init(path: String, callerID: UInt32 = getuid()) {
    self.path = path
    self.callerID = callerID
  }

  private var folder: String { (path as NSString).deletingLastPathComponent }

  /// Nil when there is no file.
  public func load() throws -> WakeConfig? {
    guard try NoFollow.exists(path) else { return nil }
    try FileTrust.check(
      path: folder, kind: .directory, label: "wake.json folder", callerID: callerID)
    try FileTrust.check(path: path, kind: .regularFile, label: "wake.json", callerID: callerID)
    var info = stat()
    guard lstat(path, &info) == 0, info.st_size <= HookLimits.configBytes else {
      throw WakeConfig.Fault(description: "\(path) is over \(HookLimits.configBytes) bytes")
    }
    return try WakeConfig.parse(NoFollow.readData(path))
  }

  public func update(_ change: (inout WakeConfig) throws -> Void) throws {
    try FlockLock.withLock(at: "\(path).lock") {
      try FileTrust.check(
        path: folder, kind: .directory, label: "wake.json folder", callerID: callerID)
      var config = try load() ?? WakeConfig()
      try change(&config)
      try AtomicFile.replace(path: path, with: config.encoded())
    }
  }
}
