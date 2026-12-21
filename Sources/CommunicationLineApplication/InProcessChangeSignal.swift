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
    let deadline = Date().addingTimeInterval(limit)
    return condition.withLock {
      while !satisfied(parked) {
        guard condition.wait(until: deadline) else { return false }
      }
      return true
    }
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
    condition.withLock { ArrivalTicket(value: generation) }
  }

  public func signal() {
    condition.withLock {
      generation += 1
      condition.broadcast()
    }
  }

  public func wait(
    since ticket: ArrivalTicket, timeout: TimeInterval, cancellation: WaitCancellation?
  ) -> ArrivalResult {
    // A cancellation wakes the condition, not a wait of its own: every parked wait looks at its own
    // token and goes back to sleep unless it is the one that was cancelled.
    cancellation?.onCancel { [condition] in
      condition.withLock { condition.broadcast() }
    }
    let deadline = Date().addingTimeInterval(timeout)
    return condition.withLock {
      parked += 1
      condition.broadcast()
      defer { parked -= 1 }
      while generation == ticket.value {
        if isClosed || cancellation?.isCancelled == true { return .timedOut }
        // `wait(until:)` returns false once the deadline has passed.
        guard condition.wait(until: deadline) else {
          return generation == ticket.value ? .timedOut : .signalled
        }
      }
      return .signalled
    }
  }
}
