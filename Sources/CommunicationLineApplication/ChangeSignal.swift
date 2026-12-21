import Foundation

/// Tells a reader that something in the store changed: a message was stored or an acknowledgement
/// was recorded. It carries no detail; the reader looks at the store.
///
/// The ticket protocol is the one of `MailArrival`: the reader takes a ticket BEFORE it reads, so a
/// change that lands between its read and its park is not missed.
public protocol ChangeSignal: Sendable {
  /// The position to hold before reading. A signal after it makes `wait` return at once.
  func ticket() -> ArrivalTicket

  /// Called after the transaction that made the change has committed.
  func signal()

  /// Parks until a signal after `ticket`, `timeout` seconds have passed, or `cancellation` is
  /// cancelled. Only the wait that holds the cancelled token ends; every other wait stays parked.
  func wait(since ticket: ArrivalTicket, timeout: TimeInterval, cancellation: WaitCancellation?)
    -> ArrivalResult
}
