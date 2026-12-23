import Foundation

/// Whether the program that shows notifications is in place after an install.
public enum NotifierInstall: Equatable, Sendable {
  case installed(String)
  case notInstalled(String)
}

/// `commline.app`: the program mail-wake shows notifications with. It is assembled and signed on
/// this Mac from the program of the build, and only files with fixed names are ever written or
/// removed.
struct NotifierBundle {
  static let programName = "commline-notifier"
  static let identifier = "com.commline.notifier"
  static let executable = "Contents/MacOS/commline-notifier"
  /// Every file of the bundle, as paths inside it. The manifest may name nothing else.
  static let files = [
    "Contents/Info.plist", executable, "Contents/Resources/commline.icns",
    "Contents/_CodeSignature/CodeResources",
  ]
  private static let innerFolders = [
    "Contents/_CodeSignature", "Contents/Resources", "Contents/MacOS", "Contents", "",
  ]
  private static let codesign = "/usr/bin/codesign"
  private static let iconutil = "/usr/bin/iconutil"
  private static let runtimeNames = ["settings.json", "window.json"]
  /// What follows the identifier in the name of a request, a result or a claimed request.
  private static let runtimeEndings = [".request.json", ".result.json", ".request.json.claimed"]

  let folder: URL
  let tools: any CommandRunning

  init(mail: MailLayout, tools: any CommandRunning) {
    folder = mail.folder.appendingPathComponent("notifier", isDirectory: true)
    self.tools = tools
  }

  var app: URL { folder.appendingPathComponent("commline.app", isDirectory: true) }
  private var staged: URL { folder.appendingPathComponent("commline.app.new", isDirectory: true) }
  private var earlier: URL { folder.appendingPathComponent("commline.app.old", isDirectory: true) }
  private var iconset: URL { folder.appendingPathComponent("commline.iconset", isDirectory: true) }

  private struct Refused: Error, CustomStringConvertible {
    let description: String
  }

  // MARK: - Install

  /// Builds the new bundle beside the old one and swaps them. `record` writes the manifest with
  /// the files that are ours, before anything they name can be left behind.
  func install(
    source: URL, version: String, listed: [MailManifest.File]?,
    record: ([MailManifest.File]) throws -> Void
  ) throws {
    for place in [folder, app, staged, earlier, iconset] {
      let kind = try FileKind(at: place)
      guard kind == .absent || kind == .folder else {
        throw Refused(description: "\(place.path) is not a folder of its own")
      }
      if listed == nil, place != folder, kind != .absent {
        throw Refused(description: "\(place.path) is there and no install placed it")
      }
    }
    let old = listed ?? []
    for place in [app, staged, earlier] {
      try requireOnlyListed(place, old, allowing: place != app)
    }
    try record(old)
    for place in [staged, earlier] { try removeBundle(place) }
    try HostFiles.makeFolder(folder, mode: 0o700)
    try assemble(source: source, version: version)
    let new = try Self.files.map {
      let data = try Data(contentsOf: staged.appendingPathComponent($0))
      return MailManifest.File(name: $0, sha256: MailInstall.sha256(data))
    }
    try record(old + new)
    if try FileKind(at: app) != .absent {
      try FileManager.default.moveItem(at: app, to: earlier)
    }
    try FileManager.default.moveItem(at: staged, to: app)
    try removeBundle(earlier)
    try record(new)
  }

  private func assemble(source: URL, version: String) throws {
    for tool in [Self.codesign, Self.iconutil]
    where !FileManager.default.isExecutableFile(atPath: tool) {
      throw Refused(description: "\(tool) is missing")
    }
    for inner in ["Contents/MacOS", "Contents/Resources"] {
      try FileManager.default.createDirectory(
        at: staged.appendingPathComponent(inner), withIntermediateDirectories: true)
    }
    try HostFiles.replace(
      try Data(contentsOf: source), at: staged.appendingPathComponent(Self.executable), mode: 0o755)
    try HostFiles.replace(
      try Self.info(version: version), at: staged.appendingPathComponent("Contents/Info.plist"),
      mode: 0o644)
    try removeOwnIconset()
    try run(source.path, ["--make-icon", iconset.path])
    try run(
      Self.iconutil,
      [
        "-c", "icns", "-o", staged.appendingPathComponent("Contents/Resources/commline.icns").path,
        iconset.path,
      ])
    try removeOwnIconset()
    try run(
      Self.codesign, ["--force", "--sign", "-", "--identifier", Self.identifier, staged.path])
  }

  private func removeOwnIconset() throws {
    guard try FileKind(at: iconset) == .folder else { return }
    try removeIcons()
    guard try FileKind(at: iconset) == .absent else {
      throw Refused(description: "\(iconset.path) holds files that no install drew")
    }
  }

  private func run(_ tool: String, _ arguments: [String]) throws {
    let result = try tools.run(tool, arguments)
    guard result.status == 0 else {
      throw Refused(description: "\(tool) failed (\(result.status)): \(result.output)")
    }
  }

  private static func info(version: String) throws -> Data {
    let contents: [String: Any] = [
      "CFBundleIdentifier": identifier,
      "CFBundleName": "commline",
      "CFBundleDisplayName": "commline",
      "CFBundleExecutable": programName,
      "CFBundleIconFile": "commline",
      "CFBundlePackageType": "APPL",
      "CFBundleShortVersionString": version,
      "CFBundleVersion": version,
      "LSMinimumSystemVersion": "26.0",
      "LSUIElement": true,
    ]
    return try PropertyListSerialization.data(
      fromPropertyList: contents, format: .xml, options: 0)
  }

  // MARK: - Removal

  /// Refuses a bundle with a file the manifest does not know. A half-made or retired copy may
  /// hold any version of the files that have our names.
  private func requireOnlyListed(
    _ bundle: URL, _ listed: [MailManifest.File], allowing anyContent: Bool
  ) throws {
    guard try FileKind(at: bundle) != .absent else { return }
    for path in try FileManager.default.subpathsOfDirectory(atPath: bundle.path) {
      let url = bundle.appendingPathComponent(path)
      if try FileKind(at: url) == .folder, Self.innerFolders.contains(path) { continue }
      guard try FileKind(at: url) == .file, Self.files.contains(path) else {
        throw Refused(description: "\(bundle.path) holds \(path), which no install placed")
      }
      if anyContent { continue }
      let hash = MailInstall.sha256(try Data(contentsOf: url))
      guard listed.contains(MailManifest.File(name: path, sha256: hash)) else {
        throw Refused(description: "\(url.path) was changed; move \(bundle.path) aside")
      }
    }
  }

  private func removeBundle(_ bundle: URL) throws {
    guard try FileKind(at: bundle) != .absent else { return }
    for file in Self.files { try unlinkFile(bundle.appendingPathComponent(file)) }
    for inner in Self.innerFolders { rmdir(bundle.appendingPathComponent(inner).path) }
  }

  /// Removes what the manifest lists and the files the two programs write. Everything else that
  /// is in the folder is returned.
  func remove(listed: [MailManifest.File]?) throws -> (removed: [String], left: [String]) {
    guard try FileKind(at: folder) != .absent else { return ([], []) }
    guard try FileKind(at: folder) == .folder else { return ([], [folder.path]) }
    var removed: [String] = []
    var left: [String] = []
    if try FileKind(at: app) == .folder, let listed {
      for path in try FileManager.default.subpathsOfDirectory(atPath: app.path).sorted() {
        let url = app.appendingPathComponent(path)
        let kind = try FileKind(at: url)
        if kind == .folder, Self.innerFolders.contains(path) { continue }
        if kind == .file, Self.files.contains(path) {
          let hash = MailInstall.sha256(try Data(contentsOf: url))
          if listed.contains(MailManifest.File(name: path, sha256: hash)) {
            try unlinkFile(url)
            removed.append(url.path)
            continue
          }
        }
        left.append(url.path)
      }
      for inner in Self.innerFolders { rmdir(app.appendingPathComponent(inner).path) }
    } else if try FileKind(at: app) != .absent {
      left.append(app.path)
    }
    // A half-made or retired copy is ours only when an install recorded that it places the bundle.
    for place in [staged, earlier] where try FileKind(at: place) != .absent {
      if listed != nil, try FileKind(at: place) == .folder, holdsOnlyOurNames(place) {
        try removeBundle(place)
      }
      if try FileKind(at: place) != .absent { left.append(place.path) }
    }
    if try FileKind(at: iconset) != .absent {
      if listed != nil, try FileKind(at: iconset) == .folder { try removeIcons() }
      if try FileKind(at: iconset) != .absent { left.append(iconset.path) }
    }
    left += try removeExchange()
    rmdir(folder.path)
    return (removed, left)
  }

  /// The drawn pictures of an install that stopped before it removed them.
  private func removeIcons() throws {
    for name in try FileManager.default.contentsOfDirectory(atPath: iconset.path)
    where name.hasPrefix("icon_") && name.hasSuffix(".png") {
      try unlinkFile(iconset.appendingPathComponent(name))
    }
    rmdir(iconset.path)
  }

  private func holdsOnlyOurNames(_ bundle: URL) -> Bool {
    do {
      try requireOnlyListed(bundle, [], allowing: true)
      return true
    } catch {
      return false
    }
  }

  private func removeExchange() throws -> [String] {
    let exchange = folder.appendingPathComponent("exchange", isDirectory: true)
    guard try FileKind(at: exchange) != .absent else { return [] }
    guard try FileKind(at: exchange) == .folder else { return [exchange.path] }
    var left: [String] = []
    for name in try FileManager.default.contentsOfDirectory(atPath: exchange.path).sorted() {
      let url = exchange.appendingPathComponent(name)
      if Self.isRuntimeFile(name), try FileKind(at: url) == .file {
        try unlinkFile(url)
      } else {
        left.append(url.path)
      }
    }
    rmdir(exchange.path)
    return left
  }

  /// The names the exchange gives its files, and no other name that only ends the same way.
  private static func isRuntimeFile(_ name: String) -> Bool {
    if runtimeNames.contains(name) { return true }
    if name.hasPrefix("."), name.hasSuffix(".new") {
      return UUID(uuidString: String(name.dropFirst().dropLast(4))) != nil
    }
    return runtimeEndings.contains {
      name.hasSuffix($0) && UUID(uuidString: String(name.dropLast($0.count))) != nil
    }
  }

  private func unlinkFile(_ url: URL) throws {
    guard unlink(url.path) == 0 || errno == ENOENT else {
      throw HostFileError.system("remove \(url.path)", errno)
    }
  }
}
