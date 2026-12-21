import Foundation

/// What the person reads before answering, in one place.
public struct ApplyScreen {
  private let home: String
  private let exists: (String) -> Bool
  private let clean: (String) -> String

  private let otherHome: Bool

  /// `clean` makes a text from the machine safe to print on a terminal. `otherHome` says that
  /// `home` is not the home folder of the account, so no path is shortened to look like one.
  public init(
    home: URL, otherHome: Bool = false, exists: @escaping (String) -> Bool,
    clean: @escaping (String) -> String
  ) {
    self.otherHome = otherHome
    self.home = home.standardizedFileURL.path
    self.exists = exists
    self.clean = clean
  }

  /// `done` are the steps an earlier run of this plan has finished, and `leftovers` the
  /// principals that a cut step of it left, which this run disables.
  public func text(
    _ plan: SetupPlan, path: String, done: Set<String>, continues: Bool = false,
    leftovers: [(agent: String, principal: String)] = []
  ) -> String {
    let left = plan.steps.enumerated().filter { !done.contains("step-\($0.offset + 1)") }
      .map(\.element)
    var lines = [
      "Plan \(clean(path)) (sha256 \(plan.sha256.prefix(12))), made from your answers. "
        + (done.isEmpty && !continues
          ? "Nothing has changed yet." : "This continues a run that stopped."),
      "", "This will:",
    ]
    if otherHome { lines.insert("This works in \(clean(home)), not in your home folder.", at: 1) }
    lines += actions(left).enumerated().map { "  \($0.offset + 1). \($0.element)" }
    lines += leftovers.map {
      "  Disable principal \(clean($0.principal)), \(quoted($0.agent)) in the store: left by "
        + "the stopped run, or made since. Its mail command file is made again. Nothing is deleted."
    }
    lines += rights("Who will be able to do what:", plan.access.filter { $0.source != "existing" })
    lines += rights("Already true today:", plan.access.filter { $0.source == "existing" })
    lines += ["", "Files that will be written or changed:"] + files(left)
    if !plan.notes.isEmpty {
      lines += ["", "Good to know:"] + plan.notes.map { "  - \(clean($0))" }
    }
    lines += ["", "To stop now, answer n. Nothing will be changed.", "Apply? [y/N] "]
    return lines.joined(separator: "\n")
  }

  // MARK: - Parts

  private func actions(_ steps: [SetupPlan.Step]) -> [String] {
    var lines: [String] = []
    var mail = false
    for step in steps {
      let words = step.arguments
      if step.program == "mail-settings" {
        if words.first == "init" { lines.append("Create the mail settings.") }
        mail = mail || words.first == "add-agent"
      } else if words.first == "install" {
        lines.append(
          words.contains("--mail-only")
            ? "Install the mail programs on this Mac."
            : "Install commline and start its service on this Mac.")
      } else if words.starts(with: ["agent", "add"]) {
        lines.append(
          "Create the agent \(quoted(value("--name", words))) in group "
            + "\(quoted(value("--family", words))).")
      } else if words.starts(with: ["grant", "add"]) {
        let target = value("--target-principal", words)
        lines.append(
          "Let \(quoted(value("--reader-principal", words))) read the mail of "
            + (target.isEmpty
              ? "group \(quoted(value("--target-family", words)))." : "\(quoted(target))."))
      } else if words.starts(with: ["rule", "add"]), words.count > 3 {
        lines.append("Let group \(quoted(words[2])) send mail to group \(quoted(words[3])).")
      } else {
        // A step this screen has no words for is shown as it will run.
        lines.append(clean(([step.program] + words).joined(separator: " ")))
      }
    }
    if mail { lines.append("Add the agents to the mail settings (asked once more).") }
    return lines
  }

  private func rights(_ heading: String, _ access: [SetupPlan.Access]) -> [String] {
    guard !access.isEmpty else { return [] }
    return ["", heading] + access.map { "  - \(sentence($0))" }
  }

  private func sentence(_ access: SetupPlan.Access) -> String {
    switch access.kind {
    case .sendRule:
      if access.who == access.whose, let group = family(access.who) {
        return "Agents of group \(quoted(group)) can send mail to each other."
      }
      let sender = family(access.who).map { "Agents of group \(quoted($0))" } ?? quoted(access.who)
      return "\(sender) can send mail to "
        + (family(access.whose).map { "group \(quoted($0))." } ?? "\(quoted(access.whose)).")
    case .grant:
      let target = family(access.whose).map { "group \(quoted($0))" } ?? quoted(access.whose)
      return "\(quoted(access.who)) can read all mail of \(target)."
    case .mailboxReader:
      return access.whose.hasPrefix("all mail ")
        ? "\(quoted(access.who)) can read \(clean(access.whose))."
        : "\(quoted(access.who)) can read the mail of \(quoted(access.whose)) (one mailbox file)."
    }
  }

  private func files(_ steps: [SetupPlan.Step]) -> [String] {
    var lines: [String] = []
    var seen: Set<String> = []
    for write in steps.flatMap(\.writes) where seen.insert(write.path).inserted {
      let new = write.before == nil && !exists(write.path)
      lines.append("  \(new ? "new    " : "change ") \(short(write.path))")
    }
    for folder in steps.flatMap(\.createsIn) where seen.insert(folder).inserted {
      lines.append("  into \(short(folder))  (more files, named as they are made)")
    }
    lines.append(
      "  into \(short(home + "/Library/Application Support/commline/setup"))  (a record of this run)"
    )
    return lines
  }

  private func family(_ text: String) -> String? {
    text.hasPrefix("family ") ? String(text.dropFirst("family ".count)) : nil
  }

  private func quoted(_ text: String) -> String {
    var name = text
    if name.hasPrefix("<principal:"), name.hasSuffix(">") {
      name = String(name.dropFirst("<principal:".count).dropLast())
    }
    return "\"\(clean(name))\""
  }

  private func value(_ option: String, _ words: [String]) -> String {
    guard let index = words.firstIndex(of: option), index + 1 < words.count else { return "" }
    return words[index + 1]
  }

  private func short(_ path: String) -> String {
    clean(!otherHome && path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path)
  }
}
