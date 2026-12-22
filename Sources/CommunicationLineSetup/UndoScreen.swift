import Foundation

/// What the person reads before answering `setup undo`, in one place.
struct UndoScreen {
  let home: String
  let otherHome: Bool
  let clean: (String) -> String

  func text(sha256: String, will: [String], kept: [String]) -> String {
    var lines = [
      "commline setup undo: what the run of plan \(sha256.prefix(12)) made. Nothing has changed yet.",
      "",
    ]
    if otherHome { lines.insert("This works in \(clean(home)), not in your home folder.", at: 1) }
    lines.append("This will:")
    lines += will.enumerated().map { "  \($0.offset + 1). \($0.element)" }
    if !kept.isEmpty {
      lines += ["", "Kept, because it cannot be taken back safely:"]
      lines += kept.map { "  - \($0)" }
    }
    lines += ["", "To stop now, answer n. Nothing will be changed.", "Undo? [y/N] "]
    return lines.joined(separator: "\n")
  }

  func short(_ path: String) -> String {
    clean(!otherHome && path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path)
  }

  func names(_ agents: [String]) -> String {
    let quoted = agents.map { "\"\(clean($0))\"" }
    guard quoted.count > 1, let last = quoted.last else { return quoted.first ?? "" }
    return quoted.dropLast().joined(separator: ", ") + " and " + last
  }
}
