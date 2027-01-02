import Foundation

/// The command line of `mail-hook`. A wrong one is status 1; the hook never exits 2, which the
/// clients read as "block".
public struct HookArguments: Sendable, Equatable {
  public struct Fault: Error, CustomStringConvertible {
    public let description: String
  }

  public enum Command: String, Sendable {
    case stop, bind, unbind, check
    case sessionStart = "session-start"
    case prompt
    case sessionEnd = "session-end"
    case turnEnded = "turn-ended"

    /// A command the client runs by itself, that must end in time and never fail.
    public var isHookEvent: Bool {
      switch self {
      case .stop, .sessionStart, .prompt, .sessionEnd, .turnEnded: return true
      case .bind, .unbind, .check: return false
      }
    }
  }

  public let command: Command
  public let client: ClientKind
  public let config: String
  private let options: [String: String]

  public subscript(_ name: String) -> String? { options[name] }

  public static let usage = """
    usage: mail-hook stop --client <claude-code|codex|qwen-code|copilot-cli> --config <wake.json>
           mail-hook session-start|prompt|session-end|turn-ended --client <c> --config <wake.json>
           mail-hook bind --config <wake.json> --client <c> --folder <dir>
                     (--as <name> [--settings-dir <d>] [--state-dir <d>]
                      | --name <n> --store <dir> --token-file <f> --commline <bin> [--state-dir <d>]
                         [--agent-entry <program>])
           mail-hook unbind --config <wake.json> --client <c> --folder <dir>
                     [the agent options of bind: then only an equal entry goes]
           mail-hook check --config <wake.json> --client <c> --folder <dir>
           mail-hook --version
    """

  private static func allowed(_ command: Command) -> Set<String> {
    let shared: Set<String> = ["--client", "--config"]
    switch command {
    case .stop, .sessionStart, .prompt, .sessionEnd, .turnEnded: return shared
    case .check: return shared.union(["--folder"])
    case .bind, .unbind:
      return shared.union([
        "--folder", "--as", "--settings-dir", "--state-dir", "--name", "--store", "--token-file",
        "--commline", "--agent-entry",
      ])
    }
  }

  public static func parse(_ arguments: [String]) throws -> HookArguments {
    guard let first = arguments.first, let command = Command(rawValue: first) else {
      throw Fault(description: usage)
    }
    var options: [String: String] = [:]
    var rest = arguments.dropFirst()
    while let flag = rest.popFirst() {
      guard allowed(command).contains(flag), options[flag] == nil, let value = rest.popFirst()
      else { throw Fault(description: "unexpected \(flag)\n\(usage)") }
      options[flag] = value
    }
    guard let clientText = options["--client"], let client = ClientKind(rawValue: clientText),
      let config = options["--config"], config.hasPrefix("/")
    else { throw Fault(description: "--client and an absolute --config are needed\n\(usage)") }
    if !command.isHookEvent, options["--folder"] == nil {
      throw Fault(description: "--folder is needed\n\(usage)")
    }
    return HookArguments(command: command, client: client, config: config, options: options)
  }
}
