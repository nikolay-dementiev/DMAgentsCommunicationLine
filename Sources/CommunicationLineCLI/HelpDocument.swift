import CommunicationLineWire

/// The document of `help --json`, version 1, built from the same catalog as the text help so that
/// the two cannot disagree. See docs/help-document.md.
enum HelpDocument {
  /// The document for the words given: every command for none, one command for the words of a
  /// command, the commands under the words for a group. Nil when the words name nothing.
  static func value(for words: [String]) -> WireValue? {
    guard let specs = specs(for: words) else { return nil }
    return .object([
      "version": .integer(1), "program": .string("commline"),
      "commands": .array(specs.map(command)),
      "global_options": .array(CommandSpecs.globalOptions.map(option)),
      "exit_statuses": .array(
        CommandExitStatus.allCases.map {
          .object([
            "code": .integer(Int64($0.rawValue)), "name": .string($0.name),
            "meaning": .string($0.meaning),
          ])
        }),
    ])
  }

  private static func specs(for words: [String]) -> [CommandSpec]? {
    if words.isEmpty { return CommandSpecs.all }
    if let (spec, rest) = CommandSpecs.find(in: words) {
      return rest.count <= spec.positionals.count ? [spec] : nil
    }
    let group = CommandSpecs.all.filter { $0.words.starts(with: words) }
    return group.isEmpty ? nil : group
  }

  private static func command(_ spec: CommandSpec) -> WireValue {
    .object([
      "words": .array(spec.words.map { .string($0) }),
      "name": .string(spec.words.joined(separator: " ")),
      "summary": .string(spec.summary), "audience": .string(spec.audience.rawValue),
      "token": .string(token(of: spec)),
      "operation": CommandCatalog.all.first { $0.spec == spec }.map { .string($0.operation) }
        ?? .null,
      "takes_json": .bool(spec.takesJSON),
      "positionals": .array(
        spec.positionals.map {
          .object(["name": .string($0.name), "summary": .string($0.summary)])
        }),
      "options": .array(spec.options.map(option)),
      "exactly_one_of": groups(spec.exactlyOneOf), "at_most_one_of": groups(spec.atMostOneOf),
      "document": spec.document.map { .object(["name": .string($0), "version": .integer(1)]) }
        ?? .null,
    ])
  }

  private static func token(of spec: CommandSpec) -> String {
    switch spec.token {
    case .none: return "none"
    case .observerAccepted: return "owner_or_observer"
    case .anyToken: return "any"
    case .ofAudience:
      switch spec.audience {
      case .agent: return "own"
      case .owner: return "owner"
      case .host: return "none"
      }
    }
  }

  private static func option(_ option: OptionSpec) -> WireValue {
    .object([
      "name": .string(option.name), "takes_value": .bool(option.takesValue),
      "placeholder": option.placeholder.map { .string($0) } ?? .null,
      "summary": .string(option.summary), "required": .bool(option.required),
      "repeatable": .bool(option.repeatable),
    ])
  }

  private static func groups(_ groups: [[String]]) -> WireValue {
    .array(groups.map { .array($0.map { .string($0) }) })
  }
}
