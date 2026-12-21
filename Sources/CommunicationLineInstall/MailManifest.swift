import Darwin
import Foundation

/// Where the mail programs live. They have a folder of their own, beside the data of the mail
/// system, because the manifest of commline needs a store folder.
public struct MailLayout: Sendable, Equatable {
  /// What an install made by hand holds, and so what its rollback keeps.
  static let handMadeProgramNames = [
    "agent-mail", "mail-settings", "mail-flip", "mail-status", "mail-retire",
  ]
  public static let programNames = handMadeProgramNames + ["mail-hook", "mail-wake"]
  /// The manifest an install made by hand wrote. It is not ours, and ours has another name.
  public static let handMadeManifestName = "manifest.txt"

  public let home: URL

  public init(home: URL) {
    self.home = home
  }

  public var folder: URL {
    home.appendingPathComponent("Library/Application Support/agent-mail", isDirectory: true)
  }
  public var binFolder: URL { folder.appendingPathComponent("bin", isDirectory: true) }
  public var manifestURL: URL { folder.appendingPathComponent("commline-mail-manifest.json") }
  public var handMadeManifestURL: URL {
    folder.appendingPathComponent(Self.handMadeManifestName)
  }
  public func program(_ name: String) -> URL { binFolder.appendingPathComponent(name) }
}

/// What the install wrote in the mail folder. It holds names and hashes, never a path: every path
/// is built from the layout, so a changed manifest cannot send a removal somewhere else.
struct MailManifest: Codable, Equatable {
  struct File: Codable, Equatable {
    var name: String
    var sha256: String
  }

  /// A folder beside `bin/` with the files of an install made by hand, as they were.
  struct Rollback: Codable, Equatable {
    static let folderPrefix = "rollback-"
    var folder: String
    var files: [File]
  }

  private enum CodingKeys: String, CodingKey {
    case version, programs, rollbacks, notifier
    case productVersion = "product_version"
  }

  static let currentVersion = 1

  var version = currentVersion
  var productVersion: String
  var programs: [File]
  var rollbacks: [Rollback]
  /// The files of `commline.app` by their paths inside it; nil when none was ever placed.
  var notifier: [File]?

  /// Why this install did not write the manifest, or nil when it may have.
  var refusal: String? {
    if version != Self.currentVersion { return "version \(version) is not one this release knows" }
    if let file = programs.first(where: { !MailLayout.programNames.contains($0.name) }) {
      return "it names \"\(file.name)\", which is not a mail program"
    }
    if let file = notifier?.first(where: { !NotifierBundle.files.contains($0.name) }) {
      return "it names \"\(file.name)\", which is not a file of commline.app"
    }
    for rollback in rollbacks {
      if !rollback.folder.hasPrefix(Rollback.folderPrefix) || rollback.folder.contains("/") {
        return "it names \"\(rollback.folder)\", which is not a rollback folder"
      }
      let known = MailLayout.handMadeProgramNames + [MailLayout.handMadeManifestName]
      if let file = rollback.files.first(where: { !known.contains($0.name) }) {
        return "its rollback names \"\(file.name)\", which the install never keeps"
      }
    }
    return nil
  }

  static func read(from url: URL) throws -> MailManifest {
    try JSONDecoder().decode(MailManifest.self, from: Data(contentsOf: url))
  }

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
    return try encoder.encode(self)
  }
}

/// What a path holds, without following a link.
enum FileKind: Equatable {
  case absent, file, folder, link, other

  init(at url: URL) throws {
    var status = stat()
    guard lstat(url.path, &status) == 0 else {
      guard errno == ENOENT else { throw HostFileError.system("look at \(url.path)", errno) }
      self = .absent
      return
    }
    switch status.st_mode & S_IFMT {
    case S_IFREG: self = .file
    case S_IFDIR: self = .folder
    case S_IFLNK: self = .link
    default: self = .other
    }
  }
}
