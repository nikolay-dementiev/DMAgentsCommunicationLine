import Foundation

/// A short-lived folder for one test. The path is short on purpose: Unix socket paths are limited.
///
/// A folder or a file that cannot be made or read ends the test process with its path: a test that
/// went on without it could pass for the wrong reason.
public final class TemporaryFolder: @unchecked Sendable {
  public let path: String

  public init(under parent: String = "/tmp") {
    let suffix = UUID().uuidString.prefix(8).lowercased()
    path = "\(parent)/am-\(suffix)"
    // Without intermediate folders: an existing folder of that name is an error too.
    do {
      try FileManager.default.createDirectory(
        atPath: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    } catch {
      fatalError("temporary folder: cannot create \(path): \(error)")
    }
  }

  deinit {
    do {
      try FileManager.default.removeItem(atPath: path)
    } catch CocoaError.fileNoSuchFile {
      // The test removed it itself.
    } catch {
      FileHandle.standardError.write(
        Data("temporary folder: cannot remove \(path): \(error)\n".utf8))
    }
  }

  public func file(_ name: String) -> String { "\(path)/\(name)" }

  @discardableResult
  public func write(_ name: String, _ text: String, mode: Int = 0o600) -> String {
    let full = file(name)
    let parent = (full as NSString).deletingLastPathComponent
    do {
      try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
    } catch {
      fatalError("temporary folder: cannot write \(full): \(error)")
    }
    guard
      FileManager.default.createFile(
        atPath: full, contents: Data(text.utf8), attributes: [.posixPermissions: mode])
    else { fatalError("temporary folder: cannot write \(full)") }
    return full
  }

  /// The text of a file, or nil when there is no such file.
  public func read(_ name: String) -> String? {
    do {
      return try String(contentsOfFile: file(name), encoding: .utf8)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      fatalError("temporary folder: cannot read \(file(name)): \(error)")
    }
  }

  public func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name)) }
}
