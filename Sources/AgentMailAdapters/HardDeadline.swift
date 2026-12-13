import Foundation

/// One deadline for a whole program, on a thread of its own, so that nothing the program waits for
/// can put it off. Either the deadline expires, or the program commits to its output first.
public final class HardDeadline: @unchecked Sendable {
  private enum Phase { case running, committed, expired }

  private let lock = NSLock()
  private var phase = Phase.running
  private let committed = DispatchSemaphore(value: 0)
  private let end: ContinuousClock.Instant

  public init(after budget: Duration, expire: @escaping @Sendable () -> Void) {
    end = ContinuousClock.now + budget
    let seconds = Double(budget.components.seconds) + Double(budget.components.attoseconds) / 1e18
    Thread.detachNewThread { [self] in
      guard committed.wait(timeout: .now() + seconds) == .timedOut else { return }
      let expired = lock.withLock {
        guard phase == .running else { return false }
        phase = .expired
        return true
      }
      if expired { expire() }
    }
  }

  /// What the program does when its time is over. The kill waits on a lock that a spawn may hold,
  /// and the record writes a file: the fallback is armed before either.
  public static func expire(
    fallback: Duration, kill: () -> Void, record: () -> Void, end: @escaping @Sendable () -> Void
  ) {
    _ = HardDeadline(after: fallback, expire: end)
    kill()
    record()
    end()
  }

  public var remaining: Duration { max(.zero, ContinuousClock.now.duration(to: end)) }

  /// True when the program may write its output without being ended; false after expiry.
  public func commit() -> Bool {
    let ok = lock.withLock {
      guard phase != .expired else { return false }
      phase = .committed
      return true
    }
    if ok { committed.signal() }
    return ok
  }
}
