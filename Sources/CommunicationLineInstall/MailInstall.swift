import CommunicationLineDomain
import CryptoKit
import Foundation

/// The writes of a mail install, one call each, so that a test can stop a run after any of them.
public protocol MailFiles: Sendable {
  /// Creates the folder with `mode` when it is not there; an existing one is left as it is.
  func makeFolder(_ url: URL, mode: Int) throws
  /// Replaces the file in one step, so a running program keeps the file it was started from.
  func write(_ data: Data, to url: URL, mode: mode_t) throws
  func move(_ source: URL, to target: URL) throws
}

public struct HostMailFiles: MailFiles {
  public init() {}

  public func makeFolder(_ url: URL, mode: Int) throws {
    if try FileKind(at: url) == .absent { try HostFiles.makeFolder(url, mode: mode) }
  }

  public func write(_ data: Data, to url: URL, mode: mode_t) throws {
    try HostFiles.replace(data, at: url, mode: mode)
  }

  public func move(_ source: URL, to target: URL) throws {
    try FileManager.default.moveItem(at: source, to: target)
  }
}

public struct MailInstallReport: Equatable, Sendable {
  public let upgraded: Bool
  public let programsFolder: String
  public let manifestPath: String
  /// Where the files of an install made by hand were kept, when this run took one over.
  public let rollbackFolder: String?
  public let home: String
  public let notifier: NotifierInstall
}

/// Places the mail programs. Everything is checked in `plan`, before the first write.
struct MailInstall {
  struct Plan {
    let programs: [(name: String, data: Data)]
    /// The manifest of an earlier install of ours.
    let earlier: MailManifest?
    /// An install made by hand that this run takes over, after keeping a copy of it.
    let handMade: HandMadeInstall?
  }

  let layout: MailLayout
  let executableFolder: URL
  let files: any MailFiles
  let tools: any CommandRunning
  /// Names the rollback folder.
  let now: @Sendable () -> Date

  func plan() throws -> Plan {
    let programs = try MailLayout.programNames.map { name in
      let source = executableFolder.appendingPathComponent(name)
      guard FileManager.default.fileExists(atPath: source.path) else {
        throw InstallError.missingExecutable(name)
      }
      return (name: name, data: try Data(contentsOf: source))
    }
    // First of all, because a look at anything inside goes through a linked folder unnoticed.
    try layout.requirePlainFolders()
    if try FileKind(at: layout.manifestURL) == .absent,
      let handMade = try HandMadeInstall.found(in: layout)
    {
      return Plan(programs: programs, earlier: nil, handMade: handMade)
    }
    try layout.requirePlainPlaces()
    let ours = try FileKind(at: layout.manifestURL) != .absent
    let earlier = ours ? try layout.trustedManifest() : nil
    try requireNoUnlistedProgram(earlier)
    return Plan(programs: programs, earlier: earlier, handMade: nil)
  }

  /// A file where a program that no install made by hand had would go, and that our manifest
  /// does not list, is somebody else's.
  private func requireNoUnlistedProgram(_ earlier: MailManifest?) throws {
    let listed = Set(earlier?.programs.map(\.name) ?? [])
    for name in MailLayout.programNames
    where !MailLayout.handMadeProgramNames.contains(name) && !listed.contains(name) {
      guard try FileKind(at: layout.program(name)) == .absent else {
        throw InstallError.mailRefused(
          "\(layout.program(name).path) is there and no install placed it; move it aside")
      }
    }
  }

  func apply(_ plan: Plan) throws -> MailInstallReport {
    try files.makeFolder(layout.folder, mode: 0o700)
    var rollbacks = plan.earlier?.rollbacks ?? []
    var kept: String?
    if let handMade = plan.handMade {
      let record = try keep(handMade)
      rollbacks.append(record)
      kept = layout.folder.appendingPathComponent(record.folder).path
    }
    var manifest = MailManifest(
      productVersion: ProductVersion.current,
      programs: plan.programs.map {
        MailManifest.File(name: $0.name, sha256: MailInstall.sha256($0.data))
      }, rollbacks: rollbacks, notifier: plan.earlier?.notifier)
    // Listed before the old manifest moves and before anything is copied, so that a run which
    // stops half way is one of ours and the next one finishes it.
    try files.write(try manifest.encoded(), to: layout.manifestURL, mode: 0o600)
    kept = try layout.moveHandMadeManifest(into: rollbacks, with: files) ?? kept
    try files.makeFolder(layout.binFolder, mode: 0o700)
    for program in plan.programs {
      try files.write(program.data, to: layout.program(program.name), mode: 0o755)
    }
    let notifier = placeNotifier(&manifest)
    return MailInstallReport(
      upgraded: plan.earlier != nil, programsFolder: layout.binFolder.path,
      manifestPath: layout.manifestURL.path, rollbackFolder: kept, home: layout.home.path,
      notifier: notifier)
  }

  /// A failure here leaves the mail programs installed: notifications are one part of them, and
  /// the reason is told to the person.
  private func placeNotifier(_ manifest: inout MailManifest) -> NotifierInstall {
    let source = executableFolder.appendingPathComponent(NotifierBundle.programName)
    guard FileManager.default.fileExists(atPath: source.path) else {
      return .notInstalled("\(NotifierBundle.programName) is not beside commline")
    }
    let bundle = NotifierBundle(mail: layout, tools: tools)
    do {
      try bundle.install(
        source: source, version: manifest.productVersion, listed: manifest.notifier
      ) { listed in
        manifest.notifier = listed
        try files.write(try manifest.encoded(), to: layout.manifestURL, mode: 0o600)
      }
    } catch {
      return .notInstalled("\(error)")
    }
    return .installed(bundle.app.path)
  }

  /// Copies the programs of the install made by hand into a new folder. Its manifest follows by
  /// a rename, once our manifest says where it belongs.
  private func keep(_ handMade: HandMadeInstall) throws -> MailManifest.Rollback {
    let name = try freeRollbackName()
    let folder = layout.folder.appendingPathComponent(name, isDirectory: true)
    try files.makeFolder(folder, mode: 0o700)
    for program in handMade.programs {
      try files.write(program.data, to: folder.appendingPathComponent(program.name), mode: 0o755)
    }
    let listed = handMade.programs.map {
      MailManifest.File(name: $0.name, sha256: MailInstall.sha256($0.data))
    }
    let manifest = MailManifest.File(
      name: MailLayout.handMadeManifestName, sha256: MailInstall.sha256(handMade.manifest))
    return MailManifest.Rollback(folder: name, files: listed + [manifest])
  }

  private func freeRollbackName() throws -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let base = MailManifest.Rollback.folderPrefix + formatter.string(from: now())
    var name = base
    var number = 1
    while try FileKind(at: layout.folder.appendingPathComponent(name)) != .absent {
      number += 1
      name = "\(base)-\(number)"
    }
    return name
  }

  static func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}

extension MailLayout {
  /// Moves `manifest.txt` into the rollback folder it was recorded for, when it is still beside
  /// `bin/`. Left there, a later uninstall would leave what looks like half an install by hand.
  func moveHandMadeManifest(into rollbacks: [MailManifest.Rollback], with files: any MailFiles)
    throws -> String?
  {
    let source = handMadeManifestURL
    guard try FileKind(at: source) == .file else { return nil }
    let hash = MailInstall.sha256(try Data(contentsOf: source))
    let recorded = MailManifest.File(name: Self.handMadeManifestName, sha256: hash)
    for rollback in rollbacks.reversed() where rollback.files.contains(recorded) {
      let folder = folder.appendingPathComponent(rollback.folder, isDirectory: true)
      let target = folder.appendingPathComponent(Self.handMadeManifestName)
      guard try FileKind(at: folder) == .folder, try FileKind(at: target) == .absent else {
        continue
      }
      try files.move(source, to: target)
      return folder.path
    }
    return nil
  }

  func requirePlainFolders() throws {
    for place in [folder, binFolder] {
      let kind = try FileKind(at: place)
      guard kind == .absent || kind == .folder else {
        throw InstallError.mailRefused("\(place.path) is not a folder of its own")
      }
    }
  }

  /// No link and nothing of another kind where an install writes or an uninstall removes.
  func requirePlainPlaces() throws {
    try requirePlainFolders()
    let places = [manifestURL, handMadeManifestURL] + Self.programNames.map(program)
    for place in places {
      let kind = try FileKind(at: place)
      guard kind == .absent || kind == .file else {
        throw InstallError.mailRefused("\(place.path) is not a plain file")
      }
    }
  }

  /// The manifest, when it can be read and is one this install could have written.
  func trustedManifest() throws -> MailManifest {
    let manifest: MailManifest
    do {
      manifest = try MailManifest.read(from: manifestURL)
    } catch {
      throw InstallError.mailRefused("\(manifestURL.path) cannot be read: \(error)")
    }
    if let refusal = manifest.refusal {
      throw InstallError.mailRefused("\(manifestURL.path) is refused: \(refusal)")
    }
    return manifest
  }
}
