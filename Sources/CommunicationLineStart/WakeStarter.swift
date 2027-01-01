import CommunicationLineApplication
import CommunicationLineDomain
import Foundation

/// The consents a starter reads.
public protocol ConsentReading {
  func entries() throws -> [Consent]
}

/// The session files a starter reads and tidies.
public protocol SessionKeeping {
  func listing() throws -> SessionListing
  func remove(sessionID: String) throws
  func discard(_ names: [String]) throws
}

extension ConsentStore: ConsentReading {}
extension SessionFiles: SessionKeeping {}

/// Puts one line into the inbox of a client session.
public protocol InboxPosting {
  /// Nothing is sent unless the program at the other end is `process`.
  func post(_ line: Data, to path: String, expecting process: ClientProcess) -> PostOutcome
}

/// Wakes an open session that has been silent, by one fixed line in its inbox.
public struct WakeStarter: Starter {
  public let kind = StartKind.wake

  public init(
    consents: any ConsentReading, sessions: any SessionKeeping, processes: any ProcessInspecting,
    poster: any InboxPosting, log: any StartLogging
  ) {}

  public func readiness(of agent: PrincipalID) -> Readiness { .noAnswer }

  public func start(_ reservation: Reservation) -> PostOutcome { .notPosted(reason: "") }

  public func stop(start: Int64) -> StopOutcome { .cannotBeStopped }
}
