import Foundation

/// A folder as `mail-hook` keeps it: the path the system resolves it to. Foundation's own
/// resolving drops `/private`, so the two would not be equal.
enum RealFolder {
  static func path(_ path: String) -> String {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard realpath(path, &buffer) != nil else {
      return URL(fileURLWithPath: path).standardizedFileURL.path
    }
    return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
  }
}
