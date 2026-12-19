/// What a hook event says to `commline presence report`. Coverage is always `turn_end`, and a
/// report never asks to be notified: nothing in this release notifies, and `notify` would hide
/// mail that is still waiting.
public struct PresenceReport: Sendable, Equatable {
  public enum Moment: Sendable, Equatable {
    case sessionStart, prompt, stopped, stoppedAndForcedATurn, sessionEnd, turnEnded
  }

  public let moment: Moment
  public let client: ClientKind
  public let sessionID: String
  public let clientPID: Int32?

  public init(moment: Moment, client: ClientKind, sessionID: String, clientPID: Int32?) {
    self.moment = moment
    self.client = client
    self.sessionID = sessionID
    self.clientPID = clientPID
  }

  /// Nil when an open session has no identified client process: the service requires one.
  public var arguments: [String]? {
    let state: String
    let turn: String
    switch moment {
    case .sessionStart, .stopped, .turnEnded: (state, turn) = ("open", "idle")
    case .prompt, .stoppedAndForcedATurn: (state, turn) = ("open", "busy")
    case .sessionEnd: (state, turn) = ("ended", "idle")
    }
    var list = [
      "presence", "report", "--client", client.rawValue, "--coverage", "turn_end",
      "--session-id", sessionID, "--state", state, "--turn", turn,
    ]
    if state == "open" {
      guard let clientPID else { return nil }
      list += ["--client-pid", String(clientPID)]
    }
    return list
  }
}
