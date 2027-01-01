/// Who can run a command.
public enum CommandAudience: String, Sendable, CaseIterable {
  /// Any principal, with its own token.
  case agent
  /// The owner, with the owner token.
  case owner
  /// Runs on the machine, without the service.
  case host
}

/// Which token a command takes, when that differs from what its audience implies.
public enum TokenRequirement: Sendable {
  /// The token of its audience: any principal's for `agent`, the owner's for `owner`.
  case ofAudience
  /// No token: the command creates the first one.
  case none
  /// The token of its audience, or the read-only observer token.
  case observerAccepted
  /// Any token the service knows: a principal's, the owner's or the observer's.
  case anyToken
}

/// One option of a command line: `--name <placeholder>` or the flag `--name`.
public struct OptionSpec: Sendable, Equatable {
  public let name: String
  /// False for a flag, which takes no value.
  public let takesValue: Bool
  /// What the value stands for in a usage line; nil for a flag.
  public let placeholder: String?
  public let summary: String
  public let required: Bool
  /// Whether the option may be given more than once.
  public let repeatable: Bool

  static func value(
    _ name: String, _ placeholder: String, _ summary: String, required: Bool = false,
    repeatable: Bool = false
  ) -> OptionSpec {
    OptionSpec(
      name: name, takesValue: true, placeholder: placeholder, summary: summary,
      required: required, repeatable: repeatable)
  }

  static func flag(_ name: String, _ summary: String) -> OptionSpec {
    OptionSpec(
      name: name, takesValue: false, placeholder: nil, summary: summary, required: false,
      repeatable: false)
  }
}

/// One positional argument of a command.
public struct PositionalSpec: Sendable, Equatable {
  public let name: String
  public let summary: String

  static func named(_ name: String, _ summary: String) -> PositionalSpec {
    PositionalSpec(name: name, summary: summary)
  }
}

/// What a command is, as `--help` and the documentation show it: the words, who may run it, what
/// it takes. It is read-only; the parser and the help text are both derived from it.
public struct CommandSpec: Sendable, Equatable {
  public let words: [String]
  public let summary: String
  public let audience: CommandAudience
  public let positionals: [PositionalSpec]
  /// The options of this command, apart from the global ones of `CommandSpecs.globalOptions`
  /// that every service command takes.
  public let options: [OptionSpec]
  /// Groups of options of which exactly one must be given.
  public let exactlyOneOf: [[String]]
  /// Groups of options of which at most one may be given. The command's own guard refuses a
  /// combination, with its own message; the group is declared so that the help shows it.
  public let atMostOneOf: [[String]]
  public let token: TokenRequirement
  /// Whether the command takes the global options (`--store`, `--socket`, `--token-file`,
  /// `--json`). Host commands declare the ones they take among their own options.
  public let takesGlobalOptions: Bool

  /// Whether the command takes `--json`.
  public var takesJSON: Bool {
    takesGlobalOptions || options.contains { $0.name == "json" }
  }

  static func service(
    _ words: [String], _ audience: CommandAudience, _ summary: String,
    positionals: [PositionalSpec] = [], options: [OptionSpec] = [],
    exactlyOneOf: [[String]] = [], atMostOneOf: [[String]] = [],
    token: TokenRequirement = .ofAudience
  ) -> CommandSpec {
    CommandSpec(
      words: words, summary: summary, audience: audience, positionals: positionals,
      options: options, exactlyOneOf: exactlyOneOf, atMostOneOf: atMostOneOf, token: token,
      takesGlobalOptions: true)
  }

  /// A command that is not sent to the service as a request of its own and takes only the options
  /// it declares. It is a `host` command when it needs no service, an `owner` command when it
  /// asks the service with the owner token.
  static func local(
    _ words: [String], _ audience: CommandAudience, _ summary: String,
    options: [OptionSpec] = [], atMostOneOf: [[String]] = []
  ) -> CommandSpec {
    CommandSpec(
      words: words, summary: summary, audience: audience, positionals: [], options: options,
      exactlyOneOf: [], atMostOneOf: atMostOneOf, token: .ofAudience, takesGlobalOptions: false)
  }

  /// Every option the command takes, its own and the global ones.
  public var acceptedOptions: [OptionSpec] {
    options + (takesGlobalOptions ? CommandSpecs.globalOptions : [])
  }

  var name: String { words.joined(separator: " ") }

  /// The name of the document the command prints under `--json`, version 1, or nil when its
  /// success output is not a versioned document. The names are listed once, in
  /// `CommandSpecs.documentNames`.
  public var document: String? { CommandSpecs.documentNames[name] }

  /// The command line in one line: the words, the positionals and the options of the command.
  /// A group of which exactly one is needed is written once, as `(--a | --b)`.
  public var usageLine: String {
    var parts = ["commline"] + words + positionals.map { "<\($0.name)>" }
    var written: Set<String> = []
    for option in options {
      guard !written.contains(option.name) else { continue }
      if let group = exactlyOneOf.first(where: { $0.contains(option.name) }) {
        written.formUnion(group)
        let members = group.compactMap { name in options.first { $0.name == name } }
        parts.append("(" + members.map(\.shown).joined(separator: " | ") + ")")
      } else if let group = atMostOneOf.first(where: { $0.contains(option.name) }) {
        written.formUnion(group)
        let members = group.compactMap { name in options.first { $0.name == name } }
        parts.append("[" + members.map(\.shown).joined(separator: " | ") + "]")
      } else {
        parts.append(option.required ? option.shown : "[\(option.shown)]")
      }
    }
    return parts.joined(separator: " ")
  }
}

extension OptionSpec {
  /// `--name <placeholder>`, or `--name` for a flag.
  var shown: String { placeholder.map { "--\(name) <\($0)>" } ?? "--\(name)" }
}

/// The catalog of every command `commline` runs, service commands and host commands alike.
public enum CommandSpecs {
  /// The commands whose `--json` output is a versioned document, by the name of the document.
  /// Every document is version 1 in this release. A command that is not here prints a plain result
  /// of the service without a version.
  static let documentNames: [String: String] = Dictionary(
    uniqueKeysWithValues: [
      "send", "inbox", "read", "wait", "whoami", "health", "setting list", "setting audit",
      "install", "uninstall", "owner recover", "agent add", "agent check", "family migrate",
      "setup discover", "setup plan", "setup apply", "setup link", "setup undo", "setup doctor",
      "autostart status", "autostart log", "autostart state",
    ].map { ($0, $0) })

  /// The options every service command takes.
  public static let globalOptions: [OptionSpec] = [
    .value("store", "folder", "the store folder; the socket of the service is inside it"),
    .value("socket", "path", "the socket of the service, instead of --store"),
    .value(
      "token-file", "path",
      "the file that holds the token; without it the token is read from standard input"),
    .flag("json", "print the answer as JSON"),
  ]

  /// Every command, service commands first.
  public static let all: [CommandSpec] = CommandCatalog.all.map(\.spec) + hostSpecs

  /// The command named by the leading words, and the words left over as positionals.
  static func find(in words: [String]) -> (CommandSpec, [String])? {
    for spec in all.sorted(by: { $0.words.count > $1.words.count })
    where words.starts(with: spec.words) {
      return (spec, Array(words.dropFirst(spec.words.count)))
    }
    return nil
  }
}
