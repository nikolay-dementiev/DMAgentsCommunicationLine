import Darwin
import Foundation

public enum FileKind: Equatable, Sendable {
  case absent, file, folder, link, other
  case unreadable(String)
}

/// The only questions discovery asks the file system. None of them changes anything.
public protocol FileProbe: Sendable {
  /// What is at `path`, without following a link there.
  func kind(of path: String) -> FileKind
}

public struct DiskFileProbe: FileProbe {
  public init() {}

  public func kind(of path: String) -> FileKind {
    var info = stat()
    guard lstat(path, &info) == 0 else {
      let code = errno
      return code == ENOENT ? .absent : .unreadable(String(cString: strerror(code)))
    }
    switch info.st_mode & S_IFMT {
    case S_IFREG: return .file
    case S_IFDIR: return .folder
    case S_IFLNK: return .link
    default: return .other
    }
  }
}
