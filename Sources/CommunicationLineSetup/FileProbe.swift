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
  /// The bytes of the regular file at `path`, which must not be a link.
  /// - Throws: when it cannot be read or holds more than `limit` bytes.
  func contents(of path: String, limit: Int) throws -> Data
  /// The names inside the folder at `path`, sorted.
  func entries(of path: String) throws -> [String]
}

public struct ProbeFailure: Error, Equatable, CustomStringConvertible {
  public let description: String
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

  public func entries(of path: String) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: path).sorted()
  }

  public func contents(of path: String, limit: Int) throws -> Data {
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw ProbeFailure(description: String(cString: strerror(errno))) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      throw ProbeFailure(description: "is not a regular file")
    }
    let data = try handle.read(upToCount: limit + 1) ?? Data()
    guard data.count <= limit else {
      throw ProbeFailure(description: "is larger than \(limit) bytes")
    }
    return data
  }
}
