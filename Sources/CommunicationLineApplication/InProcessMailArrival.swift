import CommunicationLineDomain
import Foundation

/// Wakes waiters that live in the same process as the sender. A signal bumps a counter per
/// recipient; a waiter holding an older ticket returns at once, so a send that lands between a
/// waiter's inbox check and its parking is never missed.
///
/// All state is guarded by one condition, which makes the type safe to share between threads.
public final class InProcessMailArrival: MailArrival, @unchecked Sendable {
  private let condition = NSCondition()
  private var generations: [PrincipalID: Int] = [:]
  private var parked = 0
  private var parks = 0
  private var isClosed = false

  public init() {}

  /// How many callers are parked right now.
  public var parkedWaiterCount: Int {
    condition.withLock { parked }
  }

  /// How many times any caller has parked since the start.
  package var parkCount: Int {
    condition.withLock { parks }
  }

  /// Blocks until `satisfied`, given the number of callers parked now, is true; false when `limit`
  /// passes first. It is checked again at every park, so a test need not poll. `satisfied` runs
  /// under this type's lock and must not call back into it.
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
  /// service stops, so that a waiter is answered while the store is still open.
  public func close() {
    condition.withLock {
      isClosed = true
      condition.broadcast()
    }
  }

  public func ticket(for recipient: PrincipalID) -> ArrivalTicket {
    condition.withLock { ArrivalTicket(value: generations[recipient, default: 0]) }
  }

  public func signal(recipients: Set<PrincipalID>) {
    condition.withLock {
      for recipient in recipients { generations[recipient, default: 0] += 1 }
      condition.broadcast()
    }
  }

  public func wait(for recipient: PrincipalID, since ticket: ArrivalTicket, timeout: TimeInterval)
    -> ArrivalResult
  {
    let deadline = Date().addingTimeInterval(timeout)
    return condition.withLock {
      parked += 1
      condition.broadcast()
      defer { parked -= 1 }
      var hasSlept = false
      while generations[recipient, default: 0] == ticket.value {
        if isClosed { return .timedOut }
        // Only a caller that does go to sleep counts as parked for the record.
        if !hasSlept {
          hasSlept = true
          parks += 1
        }
        // `wait(until:)` returns false once the deadline has passed.
        guard condition.wait(until: deadline) else {
          return generations[recipient, default: 0] == ticket.value ? .timedOut : .signalled
        }
      }
      return .signalled
    }
  }
}
