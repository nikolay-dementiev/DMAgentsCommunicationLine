import Foundation

/// The mail programs as they were put there by hand: `bin/` with exactly five programs, and a
/// `manifest.txt` with the SHA-256 of each. It is taken over only when it is exactly that, because
/// anything else may be somebody's work that a new program would end.
struct HandMadeInstall {
  let programs: [(name: String, data: Data)]
  let manifest: Data

  /// Nil when neither `bin/` nor `manifest.txt` is there. Throws with every difference when one
  /// of them is there and the two do not match exactly.
  static func found(in layout: MailLayout) throws -> HandMadeInstall? {
    let bin = try FileKind(at: layout.binFolder)
    let manifest = try FileKind(at: layout.handMadeManifestURL)
    // Without a list and without one of the programs there is nothing of an install to take over:
    // an uninstall leaves `bin/` behind when a file it did not place is in it.
    if manifest == .absent {
      let present = try programNamesPresent(in: layout, binKind: bin)
      if present.isEmpty { return nil }
    }
    var differences: [String] = []
    let listed = try listedHashes(in: layout, kind: manifest, differences: &differences)
    var programs: [(name: String, data: Data)] = []
    if bin == .folder {
      let entries = try FileManager.default.contentsOfDirectory(atPath: layout.binFolder.path)
      for name in entries.sorted() where !MailLayout.handMadeProgramNames.contains(name) {
        differences.append("bin/\(name) is not one of the mail programs")
      }
      for name in MailLayout.handMadeProgramNames {
        let url = layout.program(name)
        switch try FileKind(at: url) {
        case .absent: differences.append("bin/\(name) is missing")
        case .file:
          let data = try Data(contentsOf: url)
          if let hash = listed?[name], hash != MailInstall.sha256(data) {
            differences.append("bin/\(name) differs from its hash in manifest.txt")
          }
          programs.append((name, data))
        default: differences.append("bin/\(name) is not a plain file")
        }
      }
    } else {
      differences.append("bin is missing or is not a folder of its own")
    }
    guard differences.isEmpty else {
      throw InstallError.mailRefused(
        "the install made by hand in \(layout.folder.path) is not exact: "
          + differences.joined(separator: "; ")
          + "; move that folder aside and run the command again")
    }
    return HandMadeInstall(
      programs: programs, manifest: try Data(contentsOf: layout.handMadeManifestURL))
  }

  private static func programNamesPresent(in layout: MailLayout, binKind: FileKind) throws
    -> [String]
  {
    guard binKind == .folder else { return [] }
    return try MailLayout.handMadeProgramNames.filter {
      try FileKind(at: layout.program($0)) != .absent
    }
  }

  /// The hashes `manifest.txt` names, or nil when there is no list to compare with.
  private static func listedHashes(
    in layout: MailLayout, kind: FileKind, differences: inout [String]
  ) throws -> [String: String]? {
    guard kind == .file else {
      differences.append("manifest.txt is missing or is not a plain file")
      return nil
    }
    guard let text = String(data: try Data(contentsOf: layout.handMadeManifestURL), encoding: .utf8)
    else {
      differences.append("manifest.txt is not text")
      return nil
    }
    var hashes: [String: String] = [:]
    for line in text.split(separator: "\n") {
      if line.hasPrefix("commit ") || line.hasPrefix("built ") { continue }
      let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
      guard parts.count == 2, parts[0].count == 64, parts[0].allSatisfy(\.isHexDigit) else {
        differences.append("manifest.txt has a line that is not a hash and a name: \(line)")
        continue
      }
      let name = parts[1]
      if !MailLayout.handMadeProgramNames.contains(name) {
        differences.append("manifest.txt names \(name), which is not one of the mail programs")
      } else if hashes.updateValue(parts[0].lowercased(), forKey: name) != nil {
        differences.append("manifest.txt names \(name) twice")
      }
    }
    for name in MailLayout.handMadeProgramNames where hashes[name] == nil {
      differences.append("manifest.txt has no hash for \(name)")
    }
    return hashes
  }
}
