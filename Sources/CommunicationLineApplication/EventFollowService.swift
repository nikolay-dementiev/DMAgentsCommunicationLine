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
/// caller may read has happened. A request that names a run takes or renews the place of that run,
/// whether it waits or not.
public struct EventFollowService {
  /// The longest one request parks. A follower asks again after it, so a longer park gains nothing.
  public static let maximumPark: TimeInterval = 60
  private static let longestRun = 64

  private let events: EventService
  private let changes: any ChangeSignal
  private let leases: any FollowLeasing
  private let settings: any SettingsReading
  private let authenticator: any Authenticating
  private let clock: any WallClock

  public init(
    events: EventService, changes: any ChangeSignal, leases: any FollowLeasing,
    settings: any SettingsReading, authenticator: any Authenticating, clock: any WallClock
  ) {
    self.events = events
    self.changes = changes
    self.leases = leases
    self.settings = settings
    self.authenticator = authenticator
    self.clock = clock
  }

  /// - Parameters:
  ///   - run: names the run of the caller; a request that parks needs one. With it the run takes
  ///     its place, so a run past a limit is refused before it is shown anything.
  ///   - wait: how long to park when nothing is there yet; zero answers at once.
  ///   - end: the run is over: its place is given back and nothing else happens.
  ///   - fit: cuts the page to what can be sent. It runs while the request holds its place, so a
  ///     first request whose page cannot be sent holds none afterwards.
  /// - Throws: ``EventsError/invalidRun`` for a run name that is not usable, and
  ///   ``EventsError/tooManyFollowers`` when the run would take a place past a limit.
  public func events(
    token: CredentialToken, run: String?, after position: Int64, wait: TimeInterval, end: Bool,
    cancellation: WaitCancellation, fit: (EventPage) throws -> EventPage = { $0 }
  ) throws -> FollowOutcome {
    guard case .principal(let caller) = try authenticator.authenticate(token) else {
      throw IdentityError.principalCredentialRequired
    }
    let allowed = min(max(wait, 0), Self.maximumPark)
    let name = try Self.validated(run, required: end || allowed > 0)
    if end, let name {
      leases.end(principal: caller.id, run: name)
      return FollowOutcome(
        page: EventPage(events: [], names: [:], through: position, head: position),
        startedRun: false)
    }
    guard let name else {
      return FollowOutcome(
        page: try fit(try events.page(token: token, after: position)), startedRun: false)
    }
    let request = try leases.begin(
      principal: caller.id, run: name, cancellation: cancellation,
      perPrincipalLimit: try setting("limits.followers.principal", token: token),
      globalLimit: try setting("limits.followers.global", token: token))
    defer { leases.finish(request) }
    do {
      let page =
        try allowed > 0
        ? follow(token: token, after: position, allowed: allowed, cancellation: cancellation)
        : events.page(token: token, after: position)
      return FollowOutcome(page: try fit(page), startedRun: request.isNewRun)
    } catch {
      // A run that was never answered does not follow, and holds nothing.
      if request.isNewRun { leases.abandon(request) }
      throw error
    }
  }

  // MARK: - The park

  private func follow(
    token: CredentialToken, after position: Int64, allowed: TimeInterval,
    cancellation: WaitCancellation
  ) throws -> EventPage {
    let recheck = TimeInterval(try setting("messaging.wait_recheck", token: token))
    let deadline = clock.now().addingTimeInterval(allowed)
    var cursor = position
    // Time spent in parks that ran out; it bounds the loop even when the clock does not move.
    var slept: TimeInterval = 0
    while true {
      // Taken before the read, so a change that lands between the read and the park wakes it.
      let ticket = changes.ticket()
      // Each look re-checks the caller and the rights of the moment.
      let page = try events.page(token: token, after: cursor)
      if !page.events.isEmpty { return page }
      cursor = page.through
      let rest = EventPage(events: [], names: [:], through: cursor, head: page.head)
      if cancellation.isCancelled { return rest }
      let remaining = min(deadline.timeIntervalSince(clock.now()), allowed - slept)
      guard remaining > 0 else { return rest }
      let slice = min(remaining, recheck)
      if changes.wait(since: ticket, timeout: slice, cancellation: cancellation) == .timedOut {
        slept += slice
      }
    }
  }

  // MARK: - Helpers

  private static func validated(_ run: String?, required: Bool) throws -> String? {
    guard let run else {
      if required { throw EventsError.invalidRun }
      return nil
    }
    let safe = run.utf8.allSatisfy {
      ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A)
        || $0 == 0x2D || $0 == 0x5F
    }
    guard safe, !run.isEmpty, run.utf8.count <= longestRun else { throw EventsError.invalidRun }
    return run
  }

  private func setting(_ key: String, token: CredentialToken) throws -> Int {
    guard case .integer(let value) = try settings.effectiveValue(of: key, token: token),
      let size = Int(exactly: value), size >= 0
    else { throw MessagingError.invalidSetting(key: key) }
    return size
  }
}
