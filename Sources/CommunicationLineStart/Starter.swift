import CommunicationLineDomain
import Foundation

/// What a starter says about one agent at this moment.
public enum Readiness: Sendable, Equatable {
  /// The session that can be woken, and since when its turn is over.
  case ready(sessionID: String, quietSince: Date)
  /// Why it cannot be woken now. The reasons are an open list: each starter names its own.
  case notReady(reason: String)
  case noAnswer
}

/// What became of the line of one start.
public enum PostOutcome: Sendable, Equatable {
  case posted
  case notPosted(reason: String)
  /// It may be there. Nothing is posted a second time on a guess.
  case notKnown
}

public enum StopOutcome: Sendable, Equatable {
  case stopped
  case cannotBeStopped
}

/// A start the service has admitted.
public struct Reservation: Sendable, Equatable {
  public let start: Int64
  public let agent: PrincipalID
  public let sessionID: String

  public init(start: Int64, agent: PrincipalID, sessionID: String) {
    self.start = start
    self.agent = agent
    self.sessionID = sessionID
  }
}

/// One way of starting an agent. The rules, the journal and the limits know nothing more about it
/// than this.
public protocol Starter {
  var kind: StartKind { get }
  func readiness(of agent: PrincipalID) -> Readiness
  func start(_ reservation: Reservation) -> PostOutcome
  func stop(start: Int64) -> StopOutcome
}
