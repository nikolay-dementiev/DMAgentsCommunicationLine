import Foundation

/// What the person reads before answering `setup link`, in one place.
struct LinkScreen {
  struct Item {
    let path: String
    let agent: String
    let isNew: Bool
    let block: String
  }

  let home: String
  let otherHome: Bool
  let clean: (String) -> String

  func text(plan: String, sha256: String, items: [Item], hooks: [String] = []) -> String {
    var lines = [
      "Plan \(clean(plan)) (sha256 \(sha256.prefix(12))). Nothing has changed yet.", "",
      items.isEmpty
        ? "This adds the hook below. Nothing else in the files changes."
        : "This adds a short mail section at the end of these files. Nothing else in them changes.",
      "",
    ]
    if otherHome { lines.insert("This works in \(clean(home)), not in your home folder.", at: 1) }
    for item in items {
      lines.append(
        "  \(item.isNew ? "new    " : "change ") \(short(item.path))   (for \(quoted(item.agent)))")
      lines += item.block.split(separator: "\n", omittingEmptySubsequences: false).map {
        "      " + clean(String($0))
      }
    }
    if !hooks.isEmpty { lines += [""] + hooks }
    lines += [
      "", "To stop now, answer n. Nothing will be changed.",
      items.isEmpty ? "Make these changes? [y/N] " : "Add these lines? [y/N] ",
    ]
    return lines.joined(separator: "\n")
  }

  /// For `--print`: the person pastes each section into its file.
  func printed(_ items: [Item]) -> [String] {
    items.flatMap { item in
      [clean(item.path)] + item.block.split(separator: "\n").map { clean(String($0)) } + [""]
    }
  }

  private func quoted(_ name: String) -> String { "\"\(clean(name))\"" }

  func short(_ path: String) -> String {
    clean(!otherHome && path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path)
  }
}
