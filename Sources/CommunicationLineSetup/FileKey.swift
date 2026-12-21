import Foundation

/// One value for every name of one file: the file itself when it is there, so that links and hard
/// links meet. Otherwise the resolved path with the case folded, which on a volume that tells case
/// apart merges more than it should and so only refuses or lists more.
enum FileKey {
  static func of(_ path: String) -> String {
    var status = stat()
    if stat(path, &status) == 0 { return "file \(status.st_dev) \(status.st_ino)" }
    return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
      .lowercased()
  }
}
