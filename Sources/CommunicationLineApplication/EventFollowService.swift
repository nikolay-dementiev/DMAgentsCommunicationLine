import CommunicationLineDomain
import Foundation

/// What one `events` request answers: a page, and whether the request started a run that follows.
public struct FollowOutcome: Equatable, Sendable {
  public let page: EventPage
  /// The request took a new place for its run, so a log line and an activity record are due.
  public let startedRun: Bool

  public init(page: EventPage, startedRun: Bool) {
    self.page = page
    self.startedRun = startedRun
  }
}

/// The `events` request: a page at once, or, for a run that follows, a park until something the
/// caller may read has happened.
public struct EventFollowService {
  /// The longest one request parks. A follower asks again after it, so a longer park gains nothing.
  public static let maximumPark: TimeInterval = 60

  public init(
    events: EventService, changes: any ChangeSignal, leases: any FollowLeasing,
    settings: any SettingsReading, authenticator: any Authenticating, clock: any WallClock
  ) {}

  /// - Parameters:
  ///   - run: names the run of the caller; a request that parks needs one.
  ///   - wait: how long to park when nothing is there yet; zero answers at once.
  ///   - end: the run is over: its place is given back and nothing else happens.
  public func events(
    token: CredentialToken, run: String?, after position: Int64, wait: TimeInterval, end: Bool,
    cancellation: WaitCancellation
  ) throws -> FollowOutcome {
    FollowOutcome(
      page: EventPage(events: [], names: [:], through: position, head: position), startedRun: false)
  }
}
