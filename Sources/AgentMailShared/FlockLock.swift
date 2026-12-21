import Foundation

/// An advisory lock on a file, taken with `flock`. It protects cooperating facades only.
public enum FlockLock {
  public struct Failure: Error, CustomStringConvertible {
    public let description: String
  }

  /// How long to wait before the lock is tried again. The callers run on threads of their own.
  private static let retryMicroseconds: useconds_t = 20_000

  /// Runs `body` while holding an exclusive lock on `path`; gives up after `timeout` seconds.
  public static func withLock<T>(
    at path: String, timeout: TimeInterval = 5, _ body: () throws -> T
  ) throws -> T {
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let descriptor: Int32
    do {
      descriptor = try NoFollow.open(path, flags: O_RDWR | O_CREAT)
    } catch {
      throw Failure(description: "cannot open lock: \(error)")
    }
    defer { close(descriptor) }
    // A monotonic deadline: a change of the wall clock cannot shorten or stretch the wait.
    let deadline = DispatchTime.now() + timeout
    while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
      guard errno == EWOULDBLOCK, DispatchTime.now() < deadline else {
        throw Failure(description: "lock \(path) is held by another process")
      }
      usleep(retryMicroseconds)
    }
    defer { flock(descriptor, LOCK_UN) }
    return try body()
  }
}
