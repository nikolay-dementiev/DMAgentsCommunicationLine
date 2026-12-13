import Foundation

/// A short-lived folder for one test. The path is short on purpose: Unix socket paths are limited.
public final class TemporaryFolder: @unchecked Sendable {
  public let path: String

  public init(under parent: String = "/tmp") {
    let suffix = UUID().uuidString.prefix(8).lowercased()
    path = "\(parent)/am-\(suffix)"
    try? FileManager.default.createDirectory(
      atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  }

  deinit {
    try? FileManager.default.removeItem(atPath: path)
  }

  public func file(_ name: String) -> String { "\(path)/\(name)" }

  @discardableResult
  public func write(_ name: String, _ text: String, mode: Int = 0o600) -> String {
    let full = file(name)
    let parent = (full as NSString).deletingLastPathComponent
    try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
    FileManager.default.createFile(
      atPath: full, contents: Data(text.utf8), attributes: [.posixPermissions: mode])
    return full
  }

  public func read(_ name: String) -> String? {
    try? String(contentsOfFile: file(name), encoding: .utf8)
  }

  public func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name)) }
}
