import Darwin
import Foundation

/// The file in the store folder whose presence stops every start. A person can set it without the
/// service and without a token, and it stays after a reboot.
public struct StopFile: Sendable {
  private let path: String

  public init(storeFolder: URL) {
    path = storeFolder.appendingPathComponent(ServiceFiles.stopName).path
  }

  /// A file that cannot be checked counts as there: a stop must not be lost to an error.
  public func isPresent() -> Bool {
    var status = stat()
    if lstat(path, &status) == 0 { return true }
    return errno != ENOENT
  }
}
