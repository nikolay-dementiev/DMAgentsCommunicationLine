import CommunicationLineDomain
import Foundation

/// A message store that tells followers of the event stream when it has changed. The signal is sent
/// after the transaction of the change has committed, and only for a change that really happened:
/// a refused send and an acknowledgement that found nothing to do signal nothing.
public struct SignallingMessageStore: MessageStore {
  private let base: any MessageStore
  private let changes: any ChangeSignal

  public init(base: any MessageStore, changes: any ChangeSignal) {
    self.base = base
    self.changes = changes
  }

  public func send(_ message: OutgoingMessage, authorize: (SendContext) throws -> Void) throws {
    try base.send(message, authorize: authorize)
    changes.signal()
  }

  public func message(id: MessageID) throws -> StoredMessage? { try base.message(id: id) }

  public func hasPending(for recipient: PrincipalID) throws -> Bool {
    try base.hasPending(for: recipient)
  }

  public func inbox(for recipient: PrincipalID, after cursor: InboxCursor?, limit: Int) throws
    -> InboxPage
  { try base.inbox(for: recipient, after: cursor, limit: limit) }

  public func acknowledge(messageID: MessageID, recipient: PrincipalID, at instant: Date) throws
    -> AcknowledgeOutcome
  {
    let outcome = try base.acknowledge(messageID: messageID, recipient: recipient, at: instant)
    if outcome == .acknowledged { changes.signal() }
    return outcome
  }
}
