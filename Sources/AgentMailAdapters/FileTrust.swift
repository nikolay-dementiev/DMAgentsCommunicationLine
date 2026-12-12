import Foundation

/// The checks that decide whether a file or folder may be trusted: owned by the caller (or, for a
/// program, by root), and not writable by group or others. The caller id is a parameter so that a
/// test can stand in for "owned by somebody else".
public enum FileTrust {
  public struct Refusal: Error, CustomStringConvertible {
    public let description: String
  }

  public enum Kind { case regularFile, directory }

  /// `follow` decides whether a link is looked through (a program installed behind a link) or
  /// refused (state, settings and cache).
  public static func check(
    path: String, kind: Kind, label: String, callerID: UInt32, follow: Bool = false,
    rootMayOwn: Bool = false, mustExecute: Bool = false
  ) throws {
    var info = stat()
    let status = follow ? stat(path, &info) : lstat(path, &info)
    guard status == 0 else { throw Refusal(description: "\(label) \(path) cannot be inspected") }
    let type = info.st_mode & S_IFMT
    switch kind {
    case .regularFile:
      guard type == S_IFREG else {
        throw Refusal(description: "\(label) \(path) is not a regular file")
      }
    case .directory:
      guard type == S_IFDIR else {
        throw Refusal(description: "\(label) \(path) is not a real directory")
      }
    }
    guard info.st_uid == callerID || (rootMayOwn && info.st_uid == 0) else {
      throw Refusal(description: "\(label) \(path) is not owned by the caller")
    }
    guard info.st_mode & 0o022 == 0 else {
      throw Refusal(description: "\(label) \(path) is writable by group or others")
    }
    if mustExecute, info.st_mode & 0o100 == 0 {
      throw Refusal(description: "\(label) \(path) is not executable")
    }
  }
}
