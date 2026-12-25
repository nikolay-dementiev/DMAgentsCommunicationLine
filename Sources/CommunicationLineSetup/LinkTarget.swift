import Foundation

/// Who may change what is at a path.
public struct PathAccess: Equatable, Sendable {
  public let isOwn: Bool
  public let isWritableByOthers: Bool
  public let size: Int
  /// How many names the file has: a second name would keep the old bytes.
  public let names: Int

  public init(isOwn: Bool, isWritableByOthers: Bool, size: Int = 0, names: Int = 1) {
    self.size = size
    self.names = names
    self.isOwn = isOwn
    self.isWritableByOthers = isWritableByOthers
  }
}

public protocol AccessProbe: Sendable {
  /// Nil when it cannot be asked. A link is not followed.
  func access(of path: String) -> PathAccess?
  /// The first folder above `path`, from `/` down, that another account owns or that others can
  /// write without the sticky bit: there they can replace what is inside. Nil when none, or when
  /// it cannot be asked.
  func untrustedFolder(above path: String) -> String?
  /// Whether the file or folder at `path` can be written by the caller and is not locked.
  func canWrite(_ path: String) -> Bool
}

public struct DiskAccessProbe: AccessProbe {
  public init() {}

  public func access(of path: String) -> PathAccess? {
    var info = stat()
    guard lstat(path, &info) == 0 else { return nil }
    return PathAccess(
      isOwn: info.st_uid == getuid(),
      isWritableByOthers: info.st_mode & (S_IWGRP | S_IWOTH) != 0, size: Int(info.st_size),
      names: Int(info.st_nlink))
  }

  public func canWrite(_ path: String) -> Bool {
    var info = stat()
    guard lstat(path, &info) == 0, Darwin.access(path, W_OK) == 0 else { return false }
    return info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) == 0
  }

  /// The group of administrators owns the folders of the system and the home of an admin account.
  private static let administrators: gid_t = 80

  public func untrustedFolder(above path: String) -> String? {
    var folder = "/"
    var parts = path.split(separator: "/").dropLast().map(String.init)
    while true {
      var info = stat()
      guard lstat(folder, &info) == 0 else { return folder }
      let sticky = info.st_mode & S_ISVTX != 0
      let owned = info.st_uid == getuid() || info.st_uid == 0
      let others = info.st_mode & S_IWOTH != 0
      let group = info.st_mode & S_IWGRP != 0 && info.st_gid != Self.administrators
      if !owned || (!sticky && (others || group)) { return folder }
      guard !parts.isEmpty else { return nil }
      let next = parts.removeFirst()
      folder = folder == "/" ? "/" + next : folder + "/" + next
    }
  }
}

/// A file of the person that `link` may add to.
public struct LinkTarget {
  public struct Refusal: Error, Equatable, Sendable {
    public enum Code: String, Sendable {
      case linked = "target_linked"
      case notAFile = "target_not_a_file"
      case folderMissing = "target_folder_missing"
      case notYours = "target_not_yours"
      case writable = "target_writable"
      case tooLarge = "target_too_large"
      case notText = "target_not_text"
      case lineEndings = "target_line_endings"
      case tracked = "target_tracked"
      case folderWritable = "target_folder_writable"
      case locked = "target_locked"
      case notIgnored = "target_not_ignored"
    }

    public let code: Code
    public let path: String
    /// What to do, when the code alone does not say it.
    public let advice: String?

    public init(_ code: Code, _ path: String, advice: String? = nil) {
      self.code = code
      self.path = path
      self.advice = advice
    }

    public var reason: String {
      switch code {
      case .linked: "it is a link, has a second name, or a folder on the way to it is a link"
      case .notAFile: "it is not a plain file"
      case .folderMissing: "its folder is not there"
      case .notYours: "it belongs to another account"
      case .writable: "it can be changed by others (group or world writable)"
      case .tooLarge: "it is over 1 MiB"
      case .notText: "it is not UTF-8 text"
      case .lineEndings: "it mixes two kinds of line ends"
      case .folderWritable:
        "a folder on the way to it belongs to another account or can be written by others"
      case .tracked: "git tracks it, or cannot say: the added lines would be published"
      case .locked: "it, or its folder, is locked or cannot be written"
      case .notIgnored: "git does not ignore it: the next add would publish the added lines"
      }
    }

    public var wayOut: String {
      if let advice { return advice }
      return switch code {
      case .tracked: "name a file git ignores, such as CLAUDE.local.md"
      case .folderMissing: "create the folder"
      case .writable, .folderWritable:
        "take away the write right of others, or name a file elsewhere"
      default: "name another file, or correct this one"
      }
    }
  }

  static let limit = 1 << 20

  private let home: String
  private let files: any FileProbe
  private let access: any AccessProbe
  private let tracking: any TrackingProbe

  public init(
    home: URL, files: any FileProbe = DiskFileProbe(),
    access: any AccessProbe = DiskAccessProbe(), tracking: (any TrackingProbe)? = nil
  ) {
    self.home = home.standardizedFileURL.path
    self.files = files
    self.access = access
    self.tracking = tracking ?? GitTracking(files: files)
  }

  /// The bytes of the file, nil when there is none yet.
  public func read(_ path: String) throws -> Data? {
    // The links on the way can only be told from the root.
    guard path.hasPrefix("/") else {
      throw Refusal(.notAFile, path, advice: "name an absolute path")
    }
    let folder = (path as NSString).deletingLastPathComponent
    guard !between(folder).contains(where: { files.kind(of: $0) == .link }) else {
      throw Refusal(.linked, path)
    }
    // Outside the home every folder on the way is asked, so that the spelling does not matter.
    if !folder.hasPrefix(home + "/"), ancestry(of: folder).contains(where: isAPersonsLink) {
      throw Refusal(.linked, path)
    }
    switch files.kind(of: folder) {
    case .folder: break
    case .absent: throw Refusal(.folderMissing, path)
    case .link: throw Refusal(.linked, path)
    default: throw Refusal(.notAFile, path)
    }
    guard access.untrustedFolder(above: path) == nil else { throw Refusal(.folderWritable, path) }
    var data: Data?
    switch files.kind(of: path) {
    case .absent: break
    case .file: data = try contents(of: path)
    case .link: throw Refusal(.linked, path)
    default: throw Refusal(.notAFile, path)
    }
    switch tracking.state(of: path) {
    case .free: break
    case .tracked: throw Refusal(.tracked, path)
    case .notIgnored(let line, let exclude):
      throw Refusal(.notIgnored, path, advice: "add the line \(line) to \(exclude)")
    }
    return data
  }

  /// The checks of a client's settings file: those of an instruction file without git, and that
  /// it can be written. The folders may be missing; they are made under what is there.
  func clientFile(_ path: String) throws {
    var folder = (path as NSString).deletingLastPathComponent
    guard !between(folder).contains(where: { files.kind(of: $0) == .link }) else {
      throw Refusal(.linked, path)
    }
    while files.kind(of: folder) == .absent, folder != "/" {
      folder = (folder as NSString).deletingLastPathComponent
    }
    guard files.kind(of: folder) == .folder else { throw Refusal(.notAFile, path) }
    guard access.untrustedFolder(above: folder + "/file") == nil else {
      throw Refusal(.folderWritable, path)
    }
    guard access.canWrite(folder) else { throw Refusal(.locked, path) }
    switch files.kind(of: path) {
    case .absent: return
    case .file: _ = try contents(of: path, asText: false)
    case .link: throw Refusal(.linked, path)
    default: throw Refusal(.notAFile, path)
    }
    guard access.canWrite(path) else { throw Refusal(.locked, path) }
  }

  private func contents(of path: String, asText: Bool = true) throws -> Data {
    guard let found = access.access(of: path), found.isOwn else { throw Refusal(.notYours, path) }
    guard !found.isWritableByOthers else { throw Refusal(.writable, path) }
    guard found.names == 1 else { throw Refusal(.linked, path) }
    guard found.size <= Self.limit else { throw Refusal(.tooLarge, path) }
    let data = try files.contents(of: path, limit: Self.limit)
    guard asText else { return data }
    guard String(data: data, encoding: .utf8) != nil else { throw Refusal(.notText, path) }
    guard MailBlock.addition(of: "", to: data) != nil else { throw Refusal(.lineEndings, path) }
    return data
  }

  /// Links of the system itself, at the root; only root can make or change them.
  private static let systemLinks: Set<String> = ["/etc", "/tmp", "/var"]

  private func isAPersonsLink(_ path: String) -> Bool {
    !Self.systemLinks.contains(path) && files.kind(of: path) == .link
  }

  /// `folder` and every folder above it, from the root down.
  private func ancestry(of folder: String) -> [String] {
    var path = ""
    return folder.split(separator: "/").map {
      path += "/" + $0
      return path
    }
  }

  /// The folders from the home down to `folder`, the home not included. None outside it.
  private func between(_ folder: String) -> [String] {
    guard folder.hasPrefix(home + "/") else { return [] }
    var found: [String] = []
    var path = home
    for part in folder.dropFirst(home.count + 1).split(separator: "/") {
      path += "/" + part
      found.append(path)
    }
    return found
  }
}
