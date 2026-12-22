import Foundation

/// The files a write left beside a file of the person, which hold the bytes as they were.
enum Temporaries {
  private static func isOurs(_ name: String) -> Bool {
    name.range(of: #"^\.commline-link-[0-9A-F]{8}\.tmp$"#, options: .regularExpression) != nil
  }

  /// Removes what the record names for the files without a `done` line, and returns what it had
  /// to leave.
  static func remove(_ state: LinkJournal.State, clean: (String) -> String) throws -> [String] {
    try state.temporaries.keys.sorted().filter { !state.done.contains($0) }.flatMap {
      try remove(of: $0, state: state, clean: clean)
    }
  }

  /// A leftover goes only when it holds what the file held before the write or what the write
  /// put there. Anything else may be the person's newer text: it stays and is named.
  static func remove(of path: String, state: LinkJournal.State, clean: (String) -> String) throws
    -> [String]
  {
    let folder = (path as NSString).deletingLastPathComponent
    var kept: [String] = []
    for found in state.temporaries[path] ?? [] where isOurs(found.name) {
      let left = (folder as NSString).appendingPathComponent(found.name)
      // Only a plain file that an earlier run named; anything else is not ours to remove.
      guard DiskFileProbe().kind(of: left) == .file else { continue }
      let hash = PlanSteps.hex(try DiskFileProbe().contents(of: left, limit: 1 << 21))
      guard hash == found.before || hash == found.after else {
        kept.append("\(clean(left)) (it may hold your last change)")
        continue
      }
      guard unlink(left) == 0 else {
        throw ApplyIncomplete(
          reason: "\(clean(left)) holds the bytes of the file as they were and cannot be removed: "
            + String(cString: strerror(errno)))
      }
    }
    return kept
  }

  /// For a run that writes: what cannot be removed stops it.
  static func require(_ kept: [String]) throws {
    guard kept.isEmpty else {
      throw ApplyIncomplete(
        reason: "a stopped run left \(kept.joined(separator: ", ")); look at it and move it away")
    }
  }
}
