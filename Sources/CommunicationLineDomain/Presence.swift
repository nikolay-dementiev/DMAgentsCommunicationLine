import Foundation

/// How a client session of an agent can be shown new mail.
public enum ClientCoverage: String, CaseIterable, Sendable {
  /// An idle session can be woken by a waiter that ends.
  case wakes
  /// The client has a stop hook, so mail is shown when a turn ends.
  case turnEnd = "turn_end"
  /// Nothing in the client brings mail to the session.
  case nothing = "none"
}

public enum SessionState: String, CaseIterable, Sendable {
  case open, ended
}

public enum TurnState: String, CaseIterable, Sendable {
  case busy, idle
}

/// The process of a client session. A process id is used again once its process is gone, so the
/// time it started belongs to its identity.
public struct ClientProcess: Equatable, Sendable {
  public let id: Int32
  public let startMilliseconds: Int64

  public init(id: Int32, startMilliseconds: Int64) {
    self.id = id
    self.startMilliseconds = startMilliseconds
  }
}

/// What a client session of one agent last said about itself.
public struct Presence: Equatable, Sendable {
  public let client: String
  public let coverage: ClientCoverage
  /// The person asked to be told about mail that nothing delivers by itself.
  public let notify: Bool
  public let sessionID: String
  public let state: SessionState
  public let turn: TurnState
  public let process: ClientProcess?
  public let reportedAt: Date

  public init(
    client: String, coverage: ClientCoverage, notify: Bool, sessionID: String,
    state: SessionState, turn: TurnState, process: ClientProcess?, reportedAt: Date
  ) {
    self.client = client
    self.coverage = coverage
    self.notify = notify
    self.sessionID = sessionID
    self.state = state
    self.turn = turn
    self.process = process
    self.reportedAt = reportedAt
  }
}

/// Whether new mail reaches an agent now, and how. The set may grow in a later release.
public enum Reach: String, CaseIterable, Sendable {
  /// A waiter is parked: new mail starts a turn now.
  case wakes
  /// The session is mid-turn and its client shows mail when the turn ends.
  case turnEnd = "turn_end"
  /// Nothing delivers it by itself; the person is told.
  case notify
  case unreachable = "none"

  /// The first that holds, in the order of the cases. `presence` must already say `ended` for a
  /// session whose process is gone.
  public static func of(isEnabled: Bool, isListening: Bool, presence: Presence?) -> Reach {
    guard isEnabled else { return .unreachable }
    if isListening { return .wakes }
    guard let presence else { return .unreachable }
    if presence.coverage == .turnEnd, presence.state == .open, presence.turn == .busy {
      return .turnEnd
    }
    return presence.notify ? .notify : .unreachable
  }
}

public enum WaitLimits {
  /// The watches of one principal, apart from its own waits.
  public static let watchesPerPrincipal = 1
}
