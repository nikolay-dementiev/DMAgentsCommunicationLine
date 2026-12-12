import Foundation

/// An advisory lock on a file, taken with `flock`. It protects cooperating facades only.
public enum FlockLock {
  public struct Failure: Error, CustomStringConvertible {
    public let description: String
  }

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
    let deadline = Date().addingTimeInterval(timeout)
    while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
      guard errno == EWOULDBLOCK, Date() < deadline else {
        throw Failure(description: "lock \(path) is held by another process")
      }
      usleep(20_000)
    }
    defer { flock(descriptor, LOCK_UN) }
    return try body()
  }
}
