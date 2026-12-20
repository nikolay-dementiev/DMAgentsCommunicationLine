import CommunicationLineDomain
import Foundation

/// What happened at one position of the store.
public enum StoredEventKind: Equatable, Sendable {
  /// A message was stored.
  case message
  /// One recipient handled its delivery.
  case acknowledged(recipient: PrincipalID, at: Date)
}

/// What the store knows about the message of an event without loading its body: enough for the
/// access decision and for the size of the line.
public struct EventMessageSummary: Equatable, Sendable {
  /// The storage order of the message; it keys `EventStore/bodies(ofMessages:)`.
  public let sequence: Int64
  public let id: MessageID
  public let mailID: MailID
  public let sender: PrincipalID
  /// The sender's family.
  public let family: String
  /// In the order of the deliveries. Empty while retention removes the message.
  public let recipients: [PrincipalID]
  public let subject: String
  /// The UTF-8 size of the body, read without loading it.
  public let bodyBytes: Int
  public let createdAt: Date

  public init(
    sequence: Int64, id: MessageID, mailID: MailID, sender: PrincipalID, family: String,
    recipients: [PrincipalID], subject: String, bodyBytes: Int, createdAt: Date
  ) {
    self.sequence = sequence
    self.id = id
    self.mailID = mailID
    self.sender = sender
    self.family = family
    self.recipients = recipients
    self.subject = subject
    self.bodyBytes = bodyBytes
    self.createdAt = createdAt
  }
}

/// One position of the store with the message it concerns.
public struct StoredEvent: Equatable, Sendable {
  public let position: Int64
  public let kind: StoredEventKind
  public let message: EventMessageSummary

  public init(position: Int64, kind: StoredEventKind, message: EventMessageSummary) {
    self.position = position
    self.kind = kind
    self.message = message
  }
}

/// Events read in one transaction.
public struct EventScan: Equatable, Sendable {
  /// The highest position ever given, also when the event itself was deleted with its message.
  public let head: Int64
  /// In position order, all above the position asked for.
  public let events: [StoredEvent]
  /// Every position up to this one was looked at: the last one of the events when the scan stopped
  /// at its limit, `head` when the scan ran out of events.
  public let through: Int64

  public init(head: Int64, events: [StoredEvent], through: Int64) {
    self.head = head
    self.events = events
    self.through = through
  }
}

/// How a principal is shown beside an event.
public struct PrincipalName: Equatable, Sendable {
  public let family: String
  public let name: String
  public let role: String?

  public init(family: String, name: String, role: String?) {
    self.family = family
    self.name = name
    self.role = role
  }
}

/// What the event use cases need from persistence.
public protocol EventStore {
  /// At most `limit` events above `position`, and the head, read in one transaction, so a page can
  /// never show a position above the head it reports.
  func scan(after position: Int64, limit: Int) throws -> EventScan

  /// The bodies of the given messages. A message that is gone is absent from the answer.
  func bodies(ofMessages sequences: [Int64]) throws -> [Int64: String]

  /// How the principals are named now. An id that names nobody is absent from the answer.
  func names(of principals: Set<PrincipalID>) throws -> [PrincipalID: PrincipalName]
}
