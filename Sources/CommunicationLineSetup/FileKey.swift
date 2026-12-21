import Foundation

/// One value for every spelling of one file: links and `..` resolved, case folded. On a volume that
/// tells case apart this merges more than it should, which only refuses or lists more.
enum FileKey {
  static func of(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
  }
}
