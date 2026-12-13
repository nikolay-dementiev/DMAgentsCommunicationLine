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
}

/// Places the mail programs. Everything is checked in `plan`, before the first write.
struct MailInstall {
  struct Plan {
    let programs: [(name: String, data: Data)]
    /// The manifest of an earlier install of ours.
    let earlier: MailManifest?
  }

  let layout: MailLayout
  let executableFolder: URL
  let files: any MailFiles

  func plan() throws -> Plan {
    let programs = try MailLayout.programNames.map { name in
      let source = executableFolder.appendingPathComponent(name)
      guard FileManager.default.fileExists(atPath: source.path) else {
        throw InstallError.missingExecutable(name)
      }
      return (name: name, data: try Data(contentsOf: source))
    }
    try layout.requirePlainPlaces()
    guard try FileKind(at: layout.manifestURL) == .file else {
      try requireNothingInstalled()
      return Plan(programs: programs, earlier: nil)
    }
    return Plan(programs: programs, earlier: try layout.trustedManifest())
  }

  func apply(_ plan: Plan) throws -> MailInstallReport {
    let manifest = MailManifest(
      productVersion: ProductVersion.current,
      programs: plan.programs.map { MailManifest.File(name: $0.name, sha256: sha256($0.data)) },
      rollbacks: plan.earlier?.rollbacks ?? [])
    try files.makeFolder(layout.folder, mode: 0o700)
    // Listed before anything is copied, so that a run which stops half way is one of ours and the
    // next one finishes it.
    try files.write(try manifest.encoded(), to: layout.manifestURL, mode: 0o600)
    try files.makeFolder(layout.binFolder, mode: 0o700)
    for program in plan.programs {
      try files.write(program.data, to: layout.program(program.name), mode: 0o755)
    }
    return MailInstallReport(
      upgraded: plan.earlier != nil, programsFolder: layout.binFolder.path,
      manifestPath: layout.manifestURL.path, rollbackFolder: nil, home: layout.home.path)
  }

  private func requireNothingInstalled() throws {
    let bin = try FileKind(at: layout.binFolder)
    let handMade = try FileKind(at: layout.handMadeManifestURL)
    guard bin == .absent, handMade == .absent else {
      throw InstallError.mailRefused(
        "\(layout.folder.path) holds mail programs that commline did not install")
    }
  }

  private func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}

extension MailLayout {
  /// No link and nothing of another kind where an install writes or an uninstall removes.
  func requirePlainPlaces() throws {
    for place in [folder, binFolder] {
      let kind = try FileKind(at: place)
      guard kind == .absent || kind == .folder else {
        throw InstallError.mailRefused("\(place.path) is not a folder of its own")
      }
    }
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
