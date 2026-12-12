import AgentMailApplication
import Foundation

/// Keeps the last good settings document in a file, replaced atomically.
public struct JSONFileChannelCache: ChannelCache {
  private let path: String
  private let callerID: UInt32

  public init(path: String, callerID: UInt32 = getuid()) {
    self.path = path
    self.callerID = callerID
  }

  public func loadLastGood() throws -> Data? {
    var info = stat()
    if lstat(path, &info) != 0 && errno == ENOENT { return nil }
    try FileTrust.check(
      path: (path as NSString).deletingLastPathComponent, kind: .directory,
      label: "state folder", callerID: callerID)
    try FileTrust.check(
      path: path, kind: .regularFile, label: "channel cache", callerID: callerID)
    return try NoFollow.readData(path)
  }

  public func store(_ document: Data) throws {
    try AtomicFile.replace(path: path, with: document)
  }

  public func confirmUnchanged() throws {
    guard utimes(path, nil) == 0 else {
      throw CacheFailure(description: "cannot touch \(path): errno \(errno)")
    }
  }

  private struct CacheFailure: Error, CustomStringConvertible {
    let description: String
  }
}
