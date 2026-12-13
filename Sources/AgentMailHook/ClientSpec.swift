/// What differs between the clients.
public struct ClientSpec: Sendable, Equatable {
  public let kind: ClientKind
  /// The name of the end-of-turn event in the client's input.
  public let stopEvent: String
  /// Fields every end-of-turn input of this client has.
  public let requiredFields: [String]
  /// A background command of this client wakes the agent when it ends, so the agent can be asked
  /// to arm a waiter. With another client a waiter would hold the turn.
  public let wakesOnBackgroundCommand: Bool

  public static func of(_ kind: ClientKind) -> ClientSpec {
    switch kind {
    case .claudeCode:
      return ClientSpec(
        kind: kind, stopEvent: "Stop",
        requiredFields: [
          "hook_event_name", "session_id", "cwd", "transcript_path", "stop_hook_active",
        ],
        wakesOnBackgroundCommand: true)
    case .codex:
      return ClientSpec(
        kind: kind, stopEvent: "Stop",
        requiredFields: ["hook_event_name", "session_id", "cwd"],
        wakesOnBackgroundCommand: false)
    }
  }
}
