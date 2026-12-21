import AgentMailApplication
import Foundation

/// `waiter.lock`: held with `flock` for the life of the waiter, dropped by the kernel on death.
public struct FlockWaiterLock: WaiterLock {
  public struct Failure: Error, CustomStringConvertible {
    public let description: String
  }

  private final class Lease: WaiterLease, @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32?

    init(descriptor: Int32) { self.descriptor = descriptor }

    func release() {
      let held = lock.withLock { () -> Int32? in
        defer { descriptor = nil }
        return descriptor
      }
      guard let held else { return }
      flock(held, LOCK_UN)
      close(held)
    }

    deinit { release() }
  }

  private let path: String

  public init(path: String) {
    self.path = path
  }

  public func acquire() throws -> (any WaiterLease)? {
    let descriptor = try openLockFile()
    // `isHeld` probes with a shared lock for a moment; a few short retries keep that probe from
    // being mistaken for a running waiter, while a real waiter still answers "held" at once.
    var refused: Int32 = 0
    for attempt in 0..<20 {
      if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
        refused = 0
        break
      }
      refused = errno
      guard refused == EWOULDBLOCK, attempt < 19 else { break }
      usleep(5_000)
    }
    guard refused == 0 else {
      close(descriptor)
      if refused == EWOULDBLOCK { return nil }
      throw Failure(description: "cannot lock \(path): errno \(refused)")
    }
    // The pid is for people reading the file; the lock itself is what counts.
    let pid = Data("\(getpid())\n".utf8)
    ftruncate(descriptor, 0)
    _ = pid.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    return Lease(descriptor: descriptor)
  }

  /// `true` while some waiter holds the lock. Asking creates nothing: without the file nobody
  /// waits.
  public func isHeld() throws -> Bool {
    var info = stat()
    if lstat(path, &info) != 0, errno == ENOENT { return false }
    let descriptor: Int32
    do {
      // A pipe planted here would be waited for without O_NONBLOCK.
      descriptor = try NoFollow.open(path, flags: O_RDONLY | O_NONBLOCK)
    } catch {
      throw Failure(description: "cannot open lock: \(error)")
    }
    defer { close(descriptor) }
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      throw Failure(description: "\(path) is not a regular file")
    }
    if flock(descriptor, LOCK_SH | LOCK_NB) == 0 {
      flock(descriptor, LOCK_UN)
      return false
    }
    if errno == EWOULDBLOCK { return true }
    throw Failure(description: "cannot test lock \(path): errno \(errno)")
  }

  private func openLockFile() throws -> Int32 {
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    do {
      return try NoFollow.open(path, flags: O_RDWR | O_CREAT)
    } catch {
      throw Failure(description: "cannot open lock: \(error)")
    }
  }
}
