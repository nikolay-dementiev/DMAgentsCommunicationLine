import Foundation

/// The one way setup writes a file of the person.
public struct PersonFileWriter: Sendable {
  public enum Failure: Error, Equatable, CustomStringConvertible {
    /// The file is not what was read, and it was left as it is.
    case changed(String)
    case unwritable(String, String)

    public var description: String {
      switch self {
      case .changed(let path): "\(path) is not what was read"
      case .unwritable(let path, let why): "\(path) cannot be written: \(why)"
      }
    }
  }

  private static let stranded = "changed during the write; what it held is now in"

  private let exchange: @Sendable (String, String) -> Int32

  /// `exchange` swaps two files in one step and returns 0 or an error number.
  public init(exchange: @escaping @Sendable (String, String) -> Int32 = Self.swap) {
    self.exchange = exchange
  }

  public static let swap: @Sendable (String, String) -> Int32 = { one, other in
    renamex_np(one, other, UInt32(RENAME_SWAP)) == 0 ? 0 : errno
  }

  /// Puts `data` where `expected` was read from; nil means there was no file. `temporary` names a
  /// file beside it that is not there, so that the caller can write it down before the write.
  public func write(_ data: Data, to path: String, over expected: Data?, temporary: String) throws {
    let folder = (path as NSString).deletingLastPathComponent
    let beside = folder + "/" + temporary
    var mode: mode_t = 0o600
    if expected != nil {
      var info = stat()
      guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
        throw Failure.changed(path)
      }
      mode = info.st_mode & 0o7777
    }
    try create(beside, data, mode: mode)
    do {
      if let expected {
        try replace(path, with: beside, over: expected)
      } else if renamex_np(beside, path, UInt32(RENAME_EXCL)) != 0 {
        throw errno == EEXIST ? Failure.changed(path) : Failure.unwritable(path, Self.reason(errno))
      }
    } catch Failure.unwritable(let at, let why) where why.hasPrefix(Self.stranded) {
      throw Failure.unwritable(at, why)
    } catch {
      // The new bytes never went in; what is beside the file is ours while it holds them.
      if FileManager.default.fileExists(atPath: beside), !holds(beside, data) {
        throw Failure.unwritable(beside, "\(error); it may hold your last change")
      }
      if unlink(beside) != 0, errno != ENOENT {
        throw Failure.unwritable(
          beside, "\(error), and it cannot be removed: \(Self.reason(errno))")
      }
      throw error
    }
    // After a swap the old bytes are beside the file; they are not kept.
    if unlink(beside) != 0, errno != ENOENT {
      throw Failure.unwritable(beside, Self.reason(errno))
    }
  }

  private func replace(_ path: String, with beside: String, over expected: Data) throws {
    let failed = exchange(beside, path)
    switch failed {
    case 0:
      // What came out is what was really there at the moment of the write.
      guard holds(beside, expected) else {
        let back = exchange(beside, path)
        guard back == 0 else {
          // Both files stay: one of them holds bytes of the person.
          throw Failure.unwritable(
            path, "\(Self.stranded) \(beside)")
        }
        throw Failure.changed(path)
      }
    case ENOTSUP:
      guard holds(path, expected) else { throw Failure.changed(path) }
      guard rename(beside, path) == 0 else {
        throw Failure.unwritable(path, Self.reason(errno))
      }
    default: throw Failure.unwritable(path, Self.reason(failed))
    }
  }

  private func holds(_ path: String, _ expected: Data) -> Bool {
    do {
      return try DiskFileProbe().contents(of: path, limit: expected.count) == expected
    } catch {
      // Longer than what was read, a link, or not readable: not what was read.
      return false
    }
  }

  private func create(_ path: String, _ data: Data, mode: mode_t) throws {
    let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw Failure.unwritable(path, Self.reason(errno)) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    do {
      try handle.write(contentsOf: data)
      // The mask of the process cuts the mode given to `open`.
      guard fchmod(descriptor, mode) == 0, fsync(descriptor) == 0 else {
        throw Failure.unwritable(path, Self.reason(errno))
      }
    } catch {
      if unlink(path) != 0 {
        throw Failure.unwritable(path, "\(error), and it cannot be removed: \(Self.reason(errno))")
      }
      throw error
    }
  }

  private static func reason(_ code: Int32) -> String { String(cString: strerror(code)) }
}
