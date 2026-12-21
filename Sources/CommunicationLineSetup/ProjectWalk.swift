import Foundation

struct ProjectFile: Equatable {
  let path: String
  let inGitRepository: Bool

  /// A name with a folder in it matches the end of the path, a bare name the file name.
  func matches(_ names: [String]) -> Bool {
    let url = URL(fileURLWithPath: path)
    let parent = url.deletingLastPathComponent().lastPathComponent
    return names.contains { name in
      if name.contains("/") { return path.hasSuffix("/" + name) }
      // `.claude/CLAUDE.md` is matched by its own entry, not again by the bare name.
      return url.lastPathComponent == name
        && !(parent == ".claude" && names.contains(".claude/" + name))
    }
  }

  var isMailbox: Bool {
    let name = URL(fileURLWithPath: path).lastPathComponent.lowercased()
    return name.hasSuffix(".md") && name.contains("mailbox")
  }
}

/// Lists the files of the project folders the person named: a few folders deep, no link followed,
/// and no more than a fixed number of entries.
struct ProjectWalk {
  private static let depthLimit = 3
  private static let skipped: Set = [".git", ".build", "node_modules"]

  let files: any FileProbe
  let limit: Int

  func walk(_ roots: [URL], notes: inout Notes) -> (files: [ProjectFile], truncated: Bool) {
    var found: [ProjectFile] = []
    var seen = 0
    for root in roots {
      var folders = [(path: root.path, depth: 0, inGit: isInRepository(root))]
      while let folder = folders.popLast() {
        let names: [String]
        do {
          names = try files.entries(of: folder.path)
        } catch {
          notes.add(folder.path, "cannot be listed: \(error.localizedDescription)")
          continue
        }
        let inGit = folder.inGit || names.contains(".git")
        for name in names where !Self.skipped.contains(name) {
          seen += 1
          guard seen <= limit else { return (found, true) }
          let path = folder.path + "/" + name
          switch files.kind(of: path) {
          case .folder where folder.depth < Self.depthLimit:
            folders.append((path, folder.depth + 1, inGit))
          case .file, .link:
            found.append(ProjectFile(path: path, inGitRepository: inGit))
          default:
            break
          }
        }
      }
    }
    return (found.sorted { $0.path < $1.path }, false)
  }

  private func isInRepository(_ folder: URL) -> Bool {
    var current = folder.standardizedFileURL
    while current.path != "/" {
      current.deleteLastPathComponent()
      if files.kind(of: current.appendingPathComponent(".git").path) != .absent { return true }
    }
    return false
  }
}
