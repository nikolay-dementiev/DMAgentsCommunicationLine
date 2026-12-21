import Foundation

/// Who may change what is at a path.
public struct PathAccess: Equatable, Sendable {
  public let isOwn: Bool
  public let isWritableByOthers: Bool

  public init(isOwn: Bool, isWritableByOthers: Bool) {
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

  public func access(of path: String) -> PathAccess? { nil }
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
  public func read(_ path: String) throws -> Data? { nil }
}
