import Foundation

/// Who may change what is at a path.
public struct PathAccess: Equatable, Sendable {
  public let isOwn: Bool
  public let isWritableByOthers: Bool
  public let size: Int

  public init(isOwn: Bool, isWritableByOthers: Bool, size: Int = 0) {
    self.size = size
    self.isOwn = isOwn
    self.isWritableByOthers = isWritableByOthers
  }
}

public protocol AccessProbe: Sendable {
  /// Nil when it cannot be asked. A link is not followed.
  func access(of path: String) -> PathAccess?
}

public struct DiskAccessProbe: AccessProbe {
  public init() {}

  public func access(of path: String) -> PathAccess? {
    var info = stat()
    guard lstat(path, &info) == 0 else { return nil }
    return PathAccess(
      isOwn: info.st_uid == getuid(),
      isWritableByOthers: info.st_mode & (S_IWGRP | S_IWOTH) != 0, size: Int(info.st_size))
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
    }

    public let code: Code
    public let path: String

    public init(_ code: Code, _ path: String) {
      self.code = code
      self.path = path
    }

    public var reason: String {
      switch code {
      case .linked: "it is a link, or a folder on the way to it is"
      case .notAFile: "it is not a plain file"
      case .folderMissing: "its folder is not there"
      case .notYours: "it belongs to another account"
      case .writable: "it can be changed by others (group or world writable)"
      case .tooLarge: "it is over 1 MiB"
      case .notText: "it is not UTF-8 text"
      case .lineEndings: "it mixes two kinds of line ends"
      case .tracked: "git tracks it, or cannot say: the added lines would be published"
      }
    }

    public var wayOut: String {
      switch code {
      case .tracked: "name a file git does not track, such as CLAUDE.local.md"
      case .folderMissing: "create the folder"
      case .writable: "take away the write right of others"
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
    let folder = (path as NSString).deletingLastPathComponent
    guard !between(folder).contains(where: { files.kind(of: $0) == .link }) else {
      throw Refusal(.linked, path)
    }
    switch files.kind(of: folder) {
    case .folder: break
    case .absent: throw Refusal(.folderMissing, path)
    case .link: throw Refusal(.linked, path)
    default: throw Refusal(.notAFile, path)
    }
    var data: Data?
    switch files.kind(of: path) {
    case .absent: break
    case .file: data = try contents(of: path)
    case .link: throw Refusal(.linked, path)
    default: throw Refusal(.notAFile, path)
    }
    guard !tracking.isTracked(path) else { throw Refusal(.tracked, path) }
    return data
  }

  private func contents(of path: String) throws -> Data {
    guard let found = access.access(of: path), found.isOwn else { throw Refusal(.notYours, path) }
    guard !found.isWritableByOthers else { throw Refusal(.writable, path) }
    guard found.size <= Self.limit else { throw Refusal(.tooLarge, path) }
    let data = try files.contents(of: path, limit: Self.limit)
    guard String(data: data, encoding: .utf8) != nil else { throw Refusal(.notText, path) }
    guard MailBlock.addition(of: "", to: data) != nil else { throw Refusal(.lineEndings, path) }
    return data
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
