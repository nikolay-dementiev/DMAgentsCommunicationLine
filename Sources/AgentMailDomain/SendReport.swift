/// What happened on one channel during a send.
public struct ChannelResult: Sendable, Equatable {
  public enum Role: String, Sendable { case route, failover }
  public enum Outcome: Sendable, Equatable {
    case delivered
    /// The channel already held this Mail-Id (a resend, or commline's duplicate refusal).
    case alreadyThere
    case failed(String)
    case skipped(String)

    public var isDelivered: Bool {
      switch self {
      case .delivered, .alreadyThere: return true
      case .failed, .skipped: return false
      }
    }
  }

  public let channel: ChannelID
  public let role: Role
  public let outcome: Outcome

  public init(channel: ChannelID, role: Role, outcome: Outcome) {
    self.channel = channel
    self.role = role
    self.outcome = outcome
  }
}

public enum SendOutcome: String, Sendable {
  case delivered
  case partial
  case failed
}

/// The per-channel results of one send or resend and what they add up to.
public struct SendReport: Sendable, Equatable {
  public let results: [ChannelResult]

  public init(results: [ChannelResult]) {
    self.results = results
  }

  public var outcome: SendOutcome {
    let route = results.filter { $0.role == .route }
    if !route.isEmpty && route.allSatisfy({ $0.outcome.isDelivered }) { return .delivered }
    return results.contains { $0.outcome.isDelivered } ? .partial : .failed
  }

  public var exitStatus: ExitStatus {
    switch outcome {
    case .delivered: return .ok
    case .partial: return .partial
    case .failed: return .failed
    }
  }
}
