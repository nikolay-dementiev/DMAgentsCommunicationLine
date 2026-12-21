import Darwin
import Foundation

/// The plan file: created, never replaced, and readable by the person only.
public enum PlanFile {
  /// False when something is at `path` already, a link included.
  public static func create(_ data: Data, at path: String) throws -> Bool {
    let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else {
      let code = errno
      if code == EEXIST { return false }
      throw ProbeFailure(description: "cannot create \(path): \(String(cString: strerror(code)))")
    }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    try handle.write(contentsOf: data)
    try handle.close()
    return true
  }
}
