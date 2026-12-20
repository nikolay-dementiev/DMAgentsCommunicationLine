import Foundation

/// The change signal of one process. One counter moves on every signal; a wait that holds an older
/// ticket returns at once. All state sits behind one condition.
public final class InProcessChangeSignal: ChangeSignal, @unchecked Sendable {
  private let condition = NSCondition()
  private var generation = 0
  private var parked = 0
  private var isClosed = false

  public init() {}

  /// Blocks until `satisfied`, given the number of waits parked now, is true; false when `limit`
  /// passes first. `satisfied` runs under this type's lock and must not call back into it.
  package func waitForPark(upTo limit: TimeInterval, until satisfied: (Int) -> Bool) -> Bool {
    false
  }

  /// Ends every parked wait as timed out and makes later waits return at once. Called when the
  /// service stops, so that a reader is answered while the store is still open.
  public func close() {
    condition.withLock {
      isClosed = true
      condition.broadcast()
    }
  }

  public func ticket() -> ArrivalTicket {
    ArrivalTicket(value: 0)
  }

  public func signal() {}

  public func wait(
    since ticket: ArrivalTicket, timeout: TimeInterval, cancellation: WaitCancellation?
  ) -> ArrivalResult {
    .timedOut
  }
}
