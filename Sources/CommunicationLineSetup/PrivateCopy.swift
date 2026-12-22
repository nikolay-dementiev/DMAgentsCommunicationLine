import Foundation

/// A file only the caller can read, beside the record of a run.
enum PrivateCopy {
  static func write(_ data: Data, to copy: URL, clean: (String) -> String) throws {
    do {
      try FileManager.default.removeItem(at: copy)
    } catch CocoaError.fileNoSuchFile {
      // No earlier run left one.
    }
    guard
      FileManager.default.createFile(
        atPath: copy.path, contents: data, attributes: [.posixPermissions: 0o600])
    else { throw ApplyIncomplete(reason: "\(clean(copy.path)) cannot be written") }
  }
}
