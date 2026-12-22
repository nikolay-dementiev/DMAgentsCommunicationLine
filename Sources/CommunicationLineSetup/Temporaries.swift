import Foundation

/// The files a write left beside a file of the person, which hold the bytes as they were.
enum Temporaries {
  private static func isOurs(_ name: String) -> Bool {
    name.range(of: #"^\.commline-link-[0-9A-F]{8}\.tmp$"#, options: .regularExpression) != nil
  }

  /// Removes what the record names for the files without a `done` line.
  static func remove(_ state: LinkJournal.State, clean: (String) -> String) throws {
    for path in state.temporaries.keys where !state.done.contains(path) {
      try remove(of: path, state: state, clean: clean)
    }
  }

  static func remove(of path: String, state: LinkJournal.State, clean: (String) -> String) throws {
    let folder = (path as NSString).deletingLastPathComponent
    for name in state.temporaries[path] ?? [] where isOurs(name) {
      let left = (folder as NSString).appendingPathComponent(name)
      // Only a plain file that an earlier run named; anything else is not ours to remove.
      guard DiskFileProbe().kind(of: left) == .file else { continue }
      guard unlink(left) == 0 else {
        throw ApplyIncomplete(
          reason: "\(clean(left)) holds the bytes of the file as they were and cannot be removed: "
            + String(cString: strerror(errno)))
      }
    }
  }
}
