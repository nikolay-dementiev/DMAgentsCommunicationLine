import CommunicationLineDomain
import Foundation

/// A principal with the count of deliveries to it that nobody has acknowledged.
public struct PrincipalSummary: Equatable, Sendable {
  public let principal: Principal
  public let pending: Int

  public init(principal: Principal, pending: Int) {
    self.principal = principal
    self.pending = pending
  }
}

/// A principal as the owner sees it: its mail, and whether anything is listening for it now.
public struct PrincipalListing: Equatable, Sendable {
  public let principal: Principal
  public let pending: Int
  /// When the oldest parked `wait` of the principal started, or nil when none is parked.
  public let listeningSince: Date?
  /// When the parked watch of the principal started, or nil when none is parked.
  public let watchedSince: Date?
  public let reach: Reach
  /// The client session the principal last reported, or nil when it reported none.
  public let session: SessionSummary?

  public init(
    principal: Principal, pending: Int, listeningSince: Date?, watchedSince: Date?, reach: Reach,
    session: SessionSummary?
  ) {
    self.principal = principal
    self.pending = pending
    self.listeningSince = listeningSince
    self.watchedSince = watchedSince
    self.reach = reach
    self.session = session
  }
}

/// A client session as a document shows it.
public struct SessionSummary: Equatable, Sendable {
  public let client: String
  /// Nil for a reader that is not the owner: the id can name a person's session.
  public let sessionID: String?
  public let state: SessionState
  public let turn: TurnState
  public let reportedAt: Date

  public init(
    client: String, sessionID: String?, state: SessionState, turn: TurnState, reportedAt: Date
  ) {
    self.client = client
    self.sessionID = sessionID
    self.state = state
    self.turn = turn
    self.reportedAt = reportedAt
  }
}

public protocol PrincipalDirectoryStore {
  /// The principals of `family`, or of every family, sorted by family, role and name, each with its
  /// pending deliveries counted in the same read.
  func principals(family: String?) throws -> [PrincipalSummary]
  /// One principal with its pending deliveries, counted the way ``principals(family:)`` counts
  /// them, or nil when there is no such principal.
  func summary(of id: PrincipalID) throws -> PrincipalSummary?
}

/// Who exists and who listens. Only the owner may ask.
public struct DirectoryService {
  private let store: any PrincipalDirectoryStore
  private let identity: IdentityService
  private let listening: any ListeningRegistry

  private let sessions: any SessionReading

  public init(
    store: any PrincipalDirectoryStore, identity: IdentityService,
    listening: any ListeningRegistry, sessions: any SessionReading
  ) {
    self.sessions = sessions
    self.store = store
    self.identity = identity
    self.listening = listening
  }

  /// `ownerToken` may also be the observer's: the list is what a dashboard reads.
  ///
  /// - Throws: ``IdentityError/unknownFamily(_:)`` when `family` is given and has no principal.
  public func principals(family: String?, ownerToken: CredentialToken) throws
    -> [PrincipalListing]
  {
    try identity.authenticateOwnerOrObserver(ownerToken)
    let isOwner = try identity.authenticate(ownerToken) == .owner
    let summaries = try store.principals(family: family)
    if let family, summaries.isEmpty { throw IdentityError.unknownFamily(family) }
    let presences = try sessions.current()
    return summaries.map { summary in
      let id = summary.principal.id
      let listeningSince = listening.listeningSince(id)
      let presence = presences[id]
      return PrincipalListing(
        principal: summary.principal, pending: summary.pending, listeningSince: listeningSince,
        watchedSince: listening.watchedSince(id),
        reach: Reach.of(
          isEnabled: summary.principal.isEnabled, isListening: listeningSince != nil,
          presence: presence),
        session: presence.map {
          SessionSummary(
            client: $0.client, sessionID: isOwner ? $0.sessionID : nil, state: $0.state,
            turn: $0.turn, reportedAt: $0.reportedAt)
        })
    }
  }
}
