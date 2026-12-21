import Foundation

/// The checks that decide whether a file or folder may be trusted: owned by the caller (or, for a
/// program, by root), not writable by group or others, and reached only through folders that
/// nobody else can write. The caller id is a parameter so that a test can stand in for "owned by
/// somebody else".
public enum FileTrust {
  public struct Refusal: Error, CustomStringConvertible {
    public let description: String

    package init(description: String) { self.description = description }
  }

  public enum Kind { case regularFile, directory }

  /// Members of the administrators' group can become root, so their write access to a folder adds
  /// nothing to what they can already do.
  private static let administrators: gid_t = 80

  /// `follow` decides whether a link is looked through (a program installed behind a link) or
  /// refused (state, settings and cache).
  public static func check(
    path: String, kind: Kind, label: String, callerID: UInt32, follow: Bool = false,
    rootMayOwn: Bool = false, mustExecute: Bool = false
  ) throws {
    // With a slash after it the system looks through a link, whatever `follow` says.
    var path = path
    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
    var info = stat()
    let status = follow ? stat(path, &info) : lstat(path, &info)
    guard status == 0 else { throw Refusal(description: "\(label) \(path) cannot be inspected") }
    let type = info.st_mode & S_IFMT
    switch kind {
    case .regularFile:
      guard type == S_IFREG else {
        throw Refusal(description: "\(label) \(path) is not a regular file")
      }
    case .directory:
      guard type == S_IFDIR else {
        throw Refusal(description: "\(label) \(path) is not a real directory")
      }
    }
    guard info.st_uid == callerID || (rootMayOwn && info.st_uid == 0) else {
      throw Refusal(description: "\(label) \(path) is not owned by the caller")
    }
    guard info.st_mode & 0o022 == 0 else {
      throw Refusal(description: "\(label) \(path) is writable by group or others")
    }
    if mustExecute, info.st_mode & 0o100 == 0 {
      throw Refusal(description: "\(label) \(path) is not executable")
    }
    try checkFolders(above: path, of: "\(label) \(path)", callerID: callerID, follow: follow)
  }

  /// Every folder and link on the way to `path`, walked as the system walks it: a link is followed
  /// one step at a time, so the folder of a link in the middle of a chain counts as well. The walk
  /// starts at `/` (what is above the home folder belongs to root and passes by itself), ends
  /// before the item and stops at the first part that does not exist.
  package static func checkFolders(
    above path: String, of item: String, callerID: UInt32, follow: Bool = false
  ) throws {
    let absolute =
      path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path
    var rest = components(absolute)
    var current = "/"
    var hops = 0
    var info = stat()
    guard lstat(current, &info) == 0 else {
      throw Refusal(description: "\(item): the folder \(current) cannot be inspected")
    }
    try check(folder: current, info, of: item, callerID: callerID)
    while !rest.isEmpty {
      let name = rest.removeFirst()
      if name == "." { continue }
      if name == ".." {
        current = (current as NSString).deletingLastPathComponent
        continue
      }
      let next = current == "/" ? "/" + name : current + "/" + name
      guard lstat(next, &info) == 0 else {
        if errno == ENOENT { return }
        throw Refusal(description: "\(item): \(next) cannot be inspected")
      }
      if info.st_mode & S_IFMT == S_IFLNK {
        // A link says nothing by its mode, but in a sticky folder its owner can still replace it.
        try checkOwner(next, info, of: item, callerID: callerID)
        if rest.isEmpty && !follow { return }
        hops += 1
        guard hops <= 32,
          let target = try? FileManager.default.destinationOfSymbolicLink(atPath: next)
        else { throw Refusal(description: "\(item): the link \(next) cannot be followed") }
        if target.hasPrefix("/") { current = "/" }
        rest = components(target) + rest
      } else if !rest.isEmpty {
        try check(folder: next, info, of: item, callerID: callerID)
        current = next
      }
    }
  }

  private static func components(_ path: String) -> [String] {
    path.split(separator: "/").map(String.init)
  }

  private static func checkOwner(
    _ path: String, _ info: stat, of item: String, callerID: UInt32
  ) throws {
    guard info.st_uid == callerID || info.st_uid == 0 else {
      throw Refusal(
        description: "\(item) is under \(path) which another user owns; they can replace it")
    }
  }

  /// A sticky folder is accepted: there nobody can rename or remove what another user owns.
  private static func check(
    folder: String, _ info: stat, of item: String, callerID: UInt32
  ) throws {
    try checkOwner(folder, info, of: item, callerID: callerID)
    if info.st_mode & S_ISVTX != 0 { return }
    let others = info.st_mode & 0o002 != 0
    let group = info.st_mode & 0o020 != 0 && info.st_gid != administrators
    guard !others, !group else {
      throw Refusal(
        description: "\(item) is under \(folder) which others can write; they can replace it")
    }
  }
}
