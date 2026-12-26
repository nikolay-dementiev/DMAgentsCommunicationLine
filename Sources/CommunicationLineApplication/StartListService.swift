import CommunicationLineDomain
import Foundation

/// Whether the person has stopped all starts.
public protocol StartStopReading {
  func isStopped() -> Bool
}

/// A start as the list shows it: ids, counts and times, and nothing about a letter.
public struct StartRecord: Equatable, Sendable {
  public let id: Int64
  public let agent: PrincipalID
  public let kind: StartKind
  public let warmth: StartWarmth
  public let reservedCents: Int
  public let usedCents: Int?
  /// How many letters were a reason at the reservation.
  public let letters: Int
  public let reservedAt: Date
  public let postedAt: Date?
  public let activityAt: Date?
  public let endedAt: Date?
  public let outcome: StartOutcome?
  /// How many letters the start saw still wait; only for the start with the greatest mark of its
  /// agent.
  public let left: Int?
  /// When the oldest of those letters was sent.
  public let leftOldestAt: Date?

  public init(
    id: Int64, agent: PrincipalID, kind: StartKind, warmth: StartWarmth, reservedCents: Int,
    usedCents: Int?, letters: Int, reservedAt: Date, postedAt: Date?, activityAt: Date?,
    endedAt: Date?, outcome: StartOutcome?, left: Int?,
    leftOldestAt: Date?
  ) {
    self.id = id
    self.agent = agent
    self.kind = kind
    self.warmth = warmth
    self.reservedCents = reservedCents
    self.usedCents = usedCents
    self.letters = letters
    self.reservedAt = reservedAt
    self.postedAt = postedAt
    self.activityAt = activityAt
    self.endedAt = endedAt
    self.outcome = outcome
    self.left = left
    self.leftOldestAt = leftOldestAt
  }
}

/// Which starts to list.
public enum StartSelection: Equatable, Sendable {
  case all
  case open
  /// Of each agent its newest start and, when that is another one, the one with its greatest mark.
  case latest
}

public struct StartQuery: Equatable, Sendable {
  public let agent: PrincipalID?
  public let selection: StartSelection
  /// Only the starts older than this one.
  public let before: Int64?

  public init(agent: PrincipalID?, selection: StartSelection, before: Int64?) {
    self.agent = agent
    self.selection = selection
    self.before = before
  }
}

public struct StartPage: Equatable, Sendable {
  public let starts: [StartRecord]
  public let next: Int64?

  public init(starts: [StartRecord], next: Int64?) {
    self.starts = starts
    self.next = next
  }

  /// The first `count` starts, and the way to the others.
  public func prefix(_ count: Int) -> StartPage {
    guard count < starts.count else { return self }
    let kept = Array(starts.prefix(count))
    return StartPage(starts: kept, next: kept.last?.id)
  }
}

public protocol StartHistory {
  /// The starts that match, newest first.
  func records(matching query: StartQuery, limit: Int) throws -> [StartRecord]
}

/// Lists the starts for the programs that start agents and for the person's own views.
public struct StartListService {
  private let history: any StartHistory
  private let authenticator: any Authenticating
  private let settings: SettingsService

  public init(
    history: any StartHistory, authenticator: any Authenticating, settings: SettingsService
  ) {
    self.history = history
    self.authenticator = authenticator
    self.settings = settings
  }

  public func list(_ query: StartQuery, limit: Int?, token: CredentialToken) throws -> StartPage {
    switch try authenticator.authenticate(token) {
    case .owner, .observer, .starter: break
    case .principal: throw IdentityError.ownerCredentialRequired
    }
    guard case .integer(let configured) = try settings.serviceValue(of: "messaging.page_size"),
      let maximum = Int(exactly: configured)
    else { throw MessagingError.invalidSetting(key: "messaging.page_size") }
    let size = limit ?? maximum
    guard size >= 1, size <= maximum else { throw MessagingError.invalidPageLimit(size) }
    // One more than the page tells whether there is a next one.
    let found = try history.records(matching: query, limit: size + 1)
    let page = Array(found.prefix(size))
    return StartPage(starts: page, next: found.count > size ? page.last?.id : nil)
  }
}
