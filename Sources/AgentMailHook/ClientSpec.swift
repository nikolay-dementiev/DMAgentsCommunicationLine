/// The events of a client's session that the hook acts on besides the end of a turn.
public enum HookEvent: String, Sendable, CaseIterable {
  case sessionStart = "session-start"
  case prompt
  case sessionEnd = "session-end"
  /// A turn that ended without a stop: an interrupt, or a failure of the service.
  case turnEnded = "turn-ended"
}

/// How the program of a client is recognised: by its whole last name, or by the last three parts
/// of its path where an installer puts the program in a folder named for its version.
public enum ExecutableShape: Sendable, Equatable {
  case name(String)
  /// `<folder>/versions/<one part>`: the part after `versions` is the version, whatever it is.
  case versioned(folder: String)

  func matches(_ path: String) -> Bool {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    switch self {
    case .name(let name):
      return parts.last == name
    case .versioned(let folder):
      guard parts.count >= 4, !path.hasSuffix("/") else { return false }
      let tail = parts.suffix(3)
      return tail.first == folder && tail.dropFirst().first == "versions"
        && !(tail.last ?? "").isEmpty
    }
  }
}

/// What differs between the clients.
public struct ClientSpec: Sendable, Equatable {
  public let kind: ClientKind
  /// The name of the end-of-turn event in the client's input.
  public let stopEvent: String
  /// The names of the other events in the client's input.
  public let eventNames: [HookEvent: [String]]
  /// The shapes of the client's executable; no other process is taken for the client.
  public let executableShapes: [ExecutableShape]
  /// The key that holds the session id in the client's input.
  public let sessionField: String
  /// False where the input does not say which event it is, as Copilot CLI's own format.
  public let sendsEventName: Bool
  /// Fields every end-of-turn input of this client has.
  public let requiredFields: [String]
  /// A background command of this client wakes the agent when it ends, so the agent can be asked
  /// to arm a waiter. With another client a waiter would hold the turn.
  public let wakesOnBackgroundCommand: Bool

  private static let sharedEventNames: [HookEvent: [String]] = [
    .sessionStart: ["SessionStart"], .prompt: ["UserPromptSubmit"], .sessionEnd: ["SessionEnd"],
  ]

  public static func of(_ kind: ClientKind) -> ClientSpec {
    switch kind {
    case .claudeCode:
      return ClientSpec(
        kind: kind, stopEvent: "Stop",
        eventNames: Self.sharedEventNames.merging([.turnEnded: ["Interrupt", "StopFailure"]]) {
          $1
        },
        executableShapes: [.name("claude"), .name("claude.exe"), .versioned(folder: "claude")],
        sessionField: "session_id", sendsEventName: true,
        requiredFields: [
          "hook_event_name", "session_id", "cwd", "transcript_path", "stop_hook_active",
        ],
        wakesOnBackgroundCommand: true)
    case .codex:
      return ClientSpec(
        kind: kind, stopEvent: "Stop",
        eventNames: Self.sharedEventNames.merging([.turnEnded: ["Interrupt"]]) { $1 },
        executableShapes: [.name("codex")], sessionField: "session_id", sendsEventName: true,
        requiredFields: ["hook_event_name", "session_id", "cwd"],
        wakesOnBackgroundCommand: false)
    case .qwenCode:
      // No executable name is documented: the end-of-turn check works, presence does not.
      return ClientSpec(
        kind: kind, stopEvent: "Stop", eventNames: Self.sharedEventNames, executableShapes: [],
        sessionField: "session_id", sendsEventName: true,
        requiredFields: ["hook_event_name", "session_id", "cwd"],
        wakesOnBackgroundCommand: false)
    case .copilotCli:
      return ClientSpec(
        kind: kind, stopEvent: "agentStop",
        eventNames: [
          .sessionStart: ["sessionStart"], .prompt: ["userPromptSubmitted"],
          .sessionEnd: ["sessionEnd"],
        ],
        executableShapes: [], sessionField: "sessionId", sendsEventName: false,
        requiredFields: ["sessionId", "cwd"], wakesOnBackgroundCommand: false)
    }
  }
}
