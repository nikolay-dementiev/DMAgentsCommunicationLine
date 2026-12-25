import Darwin
import Foundation

/// The file in the store folder whose presence stops every start. A person can set it without the
/// service and without a token, and it stays after a reboot.
public struct StopFile: Sendable {
  public struct Failure: Error, Equatable, CustomStringConvertible {
    public let description: String
  }

  private let folder: String
  private let path: String

  public init(storeFolder: URL) {
    folder = storeFolder.path
    path = storeFolder.appendingPathComponent(ServiceFiles.stopName).path
  }

  /// A file that cannot be checked counts as there: a stop must not be lost to an error.
  public func isPresent() -> Bool {
    var status = stat()
    if lstat(path, &status) == 0 { return true }
    return errno != ENOENT
  }

  /// When the stop was set, or nil when it is not there or cannot be checked.
  public func since() -> Date? {
    var status = stat()
    guard lstat(path, &status) == 0 else { return nil }
    return Date(timeIntervalSince1970: TimeInterval(status.st_mtimespec.tv_sec))
  }

  /// Creates the file and writes it through to the disk. A stop that is there stays as it is.
  public func set() throws {
    let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    if descriptor < 0 {
      // Read before anything else can change it.
      let code = errno
      if code == EEXIST { return }
      throw failure("create", code)
    }
    defer { close(descriptor) }
    guard fsync(descriptor) == 0 else { throw failure("write", errno) }
    try synchroniseFolder()
  }

  /// Removes the file. It succeeds when there is none.
  public func clear() throws {
    if unlink(path) != 0 {
      let code = errno
      if code == ENOENT { return }
      throw failure("remove", code)
    }
    try synchroniseFolder()
  }

  private func synchroniseFolder() throws {
    let descriptor = open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard descriptor >= 0 else { throw failure("open the folder of", errno) }
    defer { close(descriptor) }
    guard fsync(descriptor) == 0 else { throw failure("write the folder of", errno) }
  }

  private func failure(_ action: String, _ code: Int32) -> Failure {
    Failure(description: "cannot \(action) \(path): \(String(cString: strerror(code)))")
  }
}
