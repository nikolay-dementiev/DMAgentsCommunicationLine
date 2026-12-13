import Foundation

/// The checks that decide whether a file or folder may be trusted: owned by the caller (or, for a
/// program, by root), not writable by group or others, and reached only through folders that
/// nobody else can write. The caller id is a parameter so that a test can stand in for "owned by
/// somebody else".
public enum FileTrust {
  public struct Refusal: Error, CustomStringConvertible {
    public let description: String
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
    for folder in folders(above: path, follow: follow) {
      try check(parent: folder, of: "\(label) \(path)", callerID: callerID)
    }
  }

  /// Every folder up to the root, both as `path` names them and as its links resolve. The walk does
  /// not stop at the home folder: what is above it belongs to root and passes by itself.
  private static func folders(above path: String, follow: Bool) -> [String] {
    var chains = [(path as NSString).deletingLastPathComponent]
    let targets = follow ? [chains[0], path] : [chains[0]]
    for (index, target) in targets.enumerated() {
      guard let real = realpath(target, nil) else { continue }
      defer { free(real) }
      let resolved = String(cString: real)
      // The resolved item itself was checked already; its folder starts the chain.
      chains.append(index == 0 ? resolved : (resolved as NSString).deletingLastPathComponent)
    }
    var seen = Set<String>()
    var folders: [String] = []
    for chain in chains {
      var current = chain
      while !current.isEmpty, seen.insert(current).inserted {
        folders.append(current)
        current = current == "/" ? "" : (current as NSString).deletingLastPathComponent
      }
    }
    return folders
  }

  /// A sticky folder is accepted: there nobody can rename or remove what another user owns.
  private static func check(parent: String, of item: String, callerID: UInt32) throws {
    var info = stat()
    guard lstat(parent, &info) == 0 else {
      throw Refusal(description: "\(item): the folder \(parent) cannot be inspected")
    }
    guard info.st_uid == callerID || info.st_uid == 0 else {
      throw Refusal(
        description: "\(item) is under \(parent) which another user owns; they can replace it")
    }
    // A link says nothing by its mode; what it points to is in the resolved chain.
    if info.st_mode & S_IFMT == S_IFLNK { return }
    if info.st_mode & S_ISVTX != 0 { return }
    let others = info.st_mode & 0o002 != 0
    let group = info.st_mode & 0o020 != 0 && info.st_gid != administrators
    guard !others, !group else {
      throw Refusal(
        description: "\(item) is under \(parent) which others can write; they can replace it")
    }
  }
}
