/// What the input of a hook says about its session besides the turn: how the turn ended, whether
/// something still runs behind it, and whether the client asks for permissions.
public struct SessionFacts: Sendable, Equatable {
  public let end: String?
  public let background: String
  public let permissions: String

  public init(end: String?, background: String, permissions: String) {
    self.end = end
    self.background = background
    self.permissions = permissions
  }
}

/// What a hook event says to `commline presence report`. Coverage is always `turn_end`, and a
/// report has no way to ask to be notified: the service knows no such request.
public struct PresenceReport: Sendable, Equatable {
  public enum Moment: Sendable, Equatable {
    case sessionStart, prompt, stopped, stoppedAndForcedATurn, sessionEnd, turnEnded
  }

  public let moment: Moment
  public let client: ClientKind
  public let sessionID: String
  public let clientPID: Int32?
  /// Said for a client that can be woken, and only about an open session.
  public let facts: SessionFacts?

  public init(
    moment: Moment, client: ClientKind, sessionID: String, clientPID: Int32?,
    facts: SessionFacts? = nil
  ) {
    self.facts = facts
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
      if let facts {
        // A turn that runs has no end, whatever the event that reported it.
        if turn == "idle", let end = facts.end { list += ["--end", end] }
        list += ["--background", facts.background, "--permissions", facts.permissions]
      }
    }
    return list
  }
}
