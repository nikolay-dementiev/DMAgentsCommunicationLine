import CommunicationLineDomain
import Foundation

/// Why a page of events was refused.
public enum EventsError: Error, Equatable {
  /// The caller asked to continue after a position higher than any the store ever gave: the store
  /// was replaced or restored from a copy.
  case positionUnknown(requested: Int64, head: Int64)
}

/// An event the caller may read, with everything its line needs.
public struct ReadableEvent: Equatable, Sendable {
  public enum Content: Equatable, Sendable {
    case message(StoredMessage)
    case acknowledged(recipient: PrincipalID, at: Date, message: EventMessageSummary)
  }

  public let position: Int64
  public let content: Content

  public init(position: Int64, content: Content) {
    self.position = position
    self.content = content
  }
}

/// One page of the events the caller may read.
public struct EventPage: Equatable, Sendable {
  public let events: [ReadableEvent]
  /// How every principal of the events is named now.
  public let names: [PrincipalID: PrincipalName]
  /// Every position up to this one was looked at: what the caller may read is in `events`, the
  /// rest is not for it. The caller continues after it.
  public let through: Int64
  /// The highest position the store ever gave.
  public let head: Int64

  public init(
    events: [ReadableEvent], names: [PrincipalID: PrincipalName], through: Int64, head: Int64
  ) {
    self.events = events
    self.names = names
    self.through = through
    self.head = head
  }
}

/// The events a caller may read, a page at a time. A page is read, checked against the rights of the
/// moment and sized to fit one frame.
public struct EventService {
  /// How many events one page looks at, readable or not.
  public static let examinedPerPage = 1_000

  public init(
    store: any EventStore, rights: any RightsStore, authenticator: any Authenticating,
    clock: any WallClock, frameBytes: Int
  ) {}

  public func page(token: CredentialToken, after position: Int64) throws -> EventPage {
    EventPage(events: [], names: [:], through: 0, head: 0)
  }
}
