import Foundation

/// The clients setup writes a hook for.
public enum HookClient: String, Sendable, CaseIterable {
  case claudeCode = "claude-code"
  case codex
  case copilot = "copilot-cli"
}

/// The entries that run `mail-hook`, one per event of a client, as `docs/agent-mail/hooks.md`
/// gives them.
public enum HookEntries {
  public enum Refusal: Error, Equatable {
    /// The home cannot be put into a command line the client reads.
    case homeNotQuotable
  }

  public struct Entry: Equatable, Sendable {
    public let event: String
    public let entry: Data
  }

  /// Where `mail-hook` and its bindings are under a home.
  private static let program = "Library/Application Support/agent-mail/bin/mail-hook"
  private static let bindings = ".config/agent-mail/wake.json"

  /// The event a client names, what `mail-hook` is told, and the seconds it may take.
  private static func events(_ client: HookClient) -> [(String, String, Int)] {
    let interrupt = ("Interrupt", "turn-ended", 2)
    let shared = [
      ("SessionStart", "session-start", 5), ("UserPromptSubmit", "prompt", 5), ("Stop", "stop", 10),
      ("SessionEnd", "session-end", 2),
    ]
    return switch client {
    case .claudeCode: shared + [interrupt, ("StopFailure", "turn-ended", 2)]
    case .codex: shared + [interrupt]
    case .copilot:
      [
        ("sessionStart", "session-start", 5), ("userPromptSubmitted", "prompt", 5),
        ("agentStop", "stop", 10), ("sessionEnd", "session-end", 5),
      ]
    }
  }

  public static func of(_ client: HookClient, home: String) throws -> [Entry] {
    // A quote, a backslash or a control character would change what the client's shell reads.
    guard client == .claudeCode || !home.unicodeScalars.contains(where: unquotable) else {
      throw Refusal.homeNotQuotable
    }
    let program = home + "/" + Self.program
    let config = home + "/" + Self.bindings
    return try events(client).map { event, word, seconds in
      let object: [String: Any]
      switch client {
      case .claudeCode:
        // With `args` no shell is involved.
        object = [
          "hooks": [
            [
              "type": "command", "command": program,
              "args": [word, "--client", client.rawValue, "--config", config], "timeout": seconds,
            ] as [String: Any]
          ]
        ]
      case .codex:
        object = [
          "hooks": [
            [
              "type": "command", "command": line(program, word, client, config),
              "timeout": seconds,
            ] as [String: Any]
          ]
        ]
      case .copilot:
        object = [
          "type": "command", "bash": line(program, word, client, config), "timeoutSec": seconds,
        ]
      }
      return Entry(
        event: event,
        entry: try JSONSerialization.data(
          withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
    }
  }

  private static func unquotable(_ scalar: Unicode.Scalar) -> Bool {
    scalar == "'" || scalar == "\\" || scalar.value < 0x20 || scalar.value == 0x7F
  }

  private static func line(
    _ program: String, _ word: String, _ client: HookClient, _ config: String
  ) -> String {
    "'\(program)' \(word) --client \(client.rawValue) --config '\(config)'"
  }

  /// Whether any hook of a settings file of the client runs `mail-hook`, in whatever form it was
  /// written: a string below `hooks` that holds the name as a path component or a word. Whether
  /// the entry is the one setup writes is another question, answered by its parsed value.
  public static func named(in data: Data) -> Bool {
    func holds(_ value: Any) -> Bool {
      if let text = value as? String {
        return text.split { " \t\r\n/'\";|&()=<>`".contains($0) }.contains("mail-hook")
      }
      if let object = value as? [String: Any] { return object.values.contains(where: holds) }
      return (value as? [Any])?.contains(where: holds) ?? false
    }
    // What cannot be read may run anything.
    guard let document = JSONSpans.value(data) as? [String: Any] else { return true }
    return document["hooks"].map(holds) ?? false
  }
}
