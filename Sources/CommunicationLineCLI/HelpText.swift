/// The text of `commline --help`, built from the command catalog and the exit statuses so that it
/// cannot disagree with what the parser accepts.
enum HelpText {
  /// The help for the words given: the whole tree for none, one command for the words of a
  /// command, the commands under the words for a group. Nil when the words name nothing.
  static func lines(for words: [String]) -> [String]? {
    if words.isEmpty { return tree() }
    if let (spec, rest) = CommandSpecs.find(in: words) {
      return rest.count <= spec.positionals.count ? command(spec) : nil
    }
    let group = CommandSpecs.all.filter { $0.words.starts(with: words) }
    return group.isEmpty ? nil : self.group(words, group)
  }

  // MARK: - The tree

  private static func tree() -> [String] {
    var lines = [
      "commline: mail between agent sessions, through a local service.",
      "",
      "usage: commline <command> [options]",
      "       commline <command> --help      what one command takes",
      "       commline help [command]        the same, as a command",
      "",
    ]
    let titles: [CommandAudience: String] = [
      .agent: "Commands for any principal (its own token):",
      .owner: "Commands for the owner (the owner token):",
      .host: "Commands that run on this machine (no service needed):",
    ]
    for audience in CommandAudience.allCases {
      lines.append(titles[audience] ?? "")
      lines += rows(CommandSpecs.all.filter { $0.audience == audience })
      lines.append("")
    }
    lines.append("Options of every service command:")
    lines += optionRows(CommandSpecs.globalOptions)
    lines.append("")
    lines.append("Exit statuses:")
    lines += CommandExitStatus.allCases.map { "  \($0.rawValue)  \($0.meaning)" }
    lines += ["", "More: docs/cli.md"]
    return lines
  }

  private static func rows(_ specs: [CommandSpec]) -> [String] {
    let width = (specs.map { $0.name.count }.max() ?? 0) + "commline ".count
    return specs.map { spec in
      let name = "commline " + spec.name
      return "  " + name + String(repeating: " ", count: width - name.count + 2) + spec.summary
    }
  }

  private static func group(_ words: [String], _ specs: [CommandSpec]) -> [String] {
    ["commands that start with \(words.joined(separator: " ")):"] + rows(specs)
      + ["", "commline <command> --help shows what one command takes."]
  }

  // MARK: - One command

  private static func command(_ spec: CommandSpec) -> [String] {
    var lines = ["usage: \(spec.usageLine)", "", spec.summary, ""]
    lines.append("Who: " + who(spec))
    if !spec.positionals.isEmpty {
      lines += ["", "Arguments:"]
      let width = spec.positionals.map { $0.name.count + 2 }.max() ?? 0
      for positional in spec.positionals {
        let shown = "<\(positional.name)>"
        lines.append(
          "  " + shown + String(repeating: " ", count: width - shown.count + 2) + positional.summary
        )
      }
    }
    if !spec.options.isEmpty {
      lines += ["", "Options:"] + optionRows(spec.options)
    }
    if !spec.exactlyOneOf.isEmpty || !spec.atMostOneOf.isEmpty {
      lines.append("")
      for group in spec.exactlyOneOf {
        lines.append("Give exactly one of " + group.map { "--\($0)" }.joined(separator: ", ") + ".")
      }
      for group in spec.atMostOneOf {
        lines.append("Give at most one of " + group.map { "--\($0)" }.joined(separator: ", ") + ".")
      }
    }
    if spec.takesGlobalOptions {
      lines += ["", "Options of every service command:"] + optionRows(CommandSpecs.globalOptions)
    }
    lines += ["", "More: commline --help, docs/cli.md"]
    return lines
  }

  private static func who(_ spec: CommandSpec) -> String {
    if spec.token == .none {
      return "the owner; no token is needed, the command creates the owner token"
    }
    var text: String
    switch spec.audience {
    case .agent: text = "any principal, with its own token"
    case .owner: text = "the owner, with the owner token"
    case .host: text = "runs on this machine; the service is not needed"
    }
    if spec.token == .observerAccepted { text += "; the observer token is accepted too" }
    if spec.token == .anyToken {
      text = "any token: a principal's, the owner's, the observer's or the starter's"
    }
    return text
  }

  private static func optionRows(_ options: [OptionSpec]) -> [String] {
    let width = options.map(\.shown.count).max() ?? 0
    return options.map { option in
      var notes: [String] = []
      if option.required { notes.append("required") }
      if option.repeatable { notes.append("may be repeated") }
      let suffix = notes.isEmpty ? "" : " (" + notes.joined(separator: ", ") + ")"
      return "  " + option.shown + String(repeating: " ", count: width - option.shown.count + 2)
        + option.summary + suffix
    }
  }
}
