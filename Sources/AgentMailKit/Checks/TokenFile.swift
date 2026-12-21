import Foundation

/// The rule for the token file of an agent: exactly 0600, a regular file (never a link), owned by
/// the caller. The file is never opened.
enum TokenFile {
  static func problem(_ path: String, callerID: UInt32) -> (code: String, message: String)? {
    var info = stat()
    guard lstat(path, &info) == 0 else {
      return ("token_file_missing", "the token file of the agent does not exist")
    }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o777 == 0o600, info.st_uid == callerID
    else {
      return (
        "token_file_mode",
        "the token file of the agent must be a regular file of mode 0600 owned by the caller"
      )
    }
    return nil
  }
}
