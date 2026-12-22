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

  public static func of(_ client: HookClient, home: String) throws -> [Entry] {
    []
  }

  /// Whether a settings file of the client has an entry that runs `mail-hook`.
  public static func named(in data: Data, by client: HookClient) -> Bool {
    false
  }
}
