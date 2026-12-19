import AgentMailApplication
import Foundation

/// A timekeeper that only the test moves. A sleep ends when `advance` takes the time past its due
/// point, or when its task is cancelled, so no limit of the waiter depends on the speed of the
/// machine or on what else runs in the test process.
final class ManualWaiterTimekeeper: WaiterTimekeeper, @unchecked Sendable {
  private struct Sleeper {
    let due: Duration
    let length: Duration
    let continuation: CheckedContinuation<Void, Error>
  }

  private let lock = NSLock()
  private var current: Duration = .zero
  private var begun = 0
  private var nextID = 0
  private var sleepers: [Int: Sleeper] = [:]
  private var cancelledSleeps: Set<Int> = []
  private var arrivals: [Int: CheckedContinuation<Void, Never>] = [:]
  private var cancelledArrivals: Set<Int> = []

  func now() -> Duration { lock.withLock { current } }

  /// Returns once `count` sleeps have begun in all, however many of them have ended since.
  func untilSleepsBegun(_ count: Int) async {
    while lock.withLock({ begun }) < count {
      try? await Task.sleep(for: .milliseconds(2))
      if Task.isCancelled { return }
    }
  }

  /// Returns when the number of sleeps in progress satisfies `condition`. A sleep that ends or is
  /// cancelled gives no notice, so the count is read again until it does.
  func untilSleepers(_ condition: (Int) -> Bool) async {
    while !condition(lock.withLock { sleepers.count }) {
      try? await Task.sleep(for: .milliseconds(2))
      if Task.isCancelled { return }
    }
  }

  func sleep(for duration: Duration) async throws {
    let id = newID()
    lock.withLock { begun += 1 }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, Error>) in
        let registered = lock.withLock { () -> [CheckedContinuation<Void, Never>]? in
          if cancelledSleeps.remove(id) != nil { return nil }
          sleepers[id] = Sleeper(
            due: current + duration, length: duration, continuation: continuation)
          defer { arrivals = [:] }
          return Array(arrivals.values)
        }
        guard let registered else {
          continuation.resume(throwing: CancellationError())
          return
        }
        registered.forEach { $0.resume() }
      }
    } onCancel: {
      let taken = lock.withLock { () -> CheckedContinuation<Void, Error>? in
        if let sleeper = sleepers.removeValue(forKey: id) { return sleeper.continuation }
        cancelledSleeps.insert(id)
        return nil
      }
      taken?.resume(throwing: CancellationError())
    }
  }

  /// Takes the time `step` forward and ends every sleep that is due.
  func advance(by step: Duration) {
    let due = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
      current += step
      let ready = sleepers.filter { $0.value.due <= current }
      ready.keys.forEach { sleepers[$0] = nil }
      return ready.values.map(\.continuation)
    }
    due.forEach { $0.resume() }
  }

  /// Returns once something sleeps (a sleep of exactly `length` when one is named). The waiter
  /// reaches a sleep at every rest point of its loop, so this is where a test can act on it.
  func untilSleeping(for length: Duration? = nil) async {
    while !isSleeping(for: length) {
      await nextSleep(for: length)
      if Task.isCancelled { return }
    }
  }

  /// Moves the time forward by `total` in steps of `step`; each step waits for the waiter to sleep.
  func elapse(_ total: Duration, step: Duration) async {
    var left = total
    while left > .zero {
      await untilSleeping()
      if Task.isCancelled { return }
      let move = min(step, left)
      advance(by: move)
      left -= move
    }
  }

  /// Moves the time forward by `step` whenever something sleeps, until `condition` holds.
  /// False when the task is cancelled first.
  @discardableResult
  func elapse(step: Duration, until condition: () -> Bool) async -> Bool {
    while !condition() {
      await untilSleeping()
      if Task.isCancelled { return false }
      advance(by: step)
    }
    return true
  }

  /// A task that moves the time forward by `step` whenever something sleeps.
  func drive(step: Duration) -> Task<Void, Never> {
    Task {
      while !Task.isCancelled {
        await untilSleeping()
        if Task.isCancelled { return }
        advance(by: step)
      }
    }
  }

  private func isSleeping(for length: Duration?) -> Bool {
    lock.withLock { isSleepingLocked(for: length) }
  }

  private func isSleepingLocked(for length: Duration?) -> Bool {
    guard let length else { return !sleepers.isEmpty }
    return sleepers.values.contains { $0.length == length }
  }

  private func newID() -> Int {
    lock.withLock {
      nextID += 1
      return nextID
    }
  }

  /// Returns when a sleep of `length` is in progress or starts, or when the task is cancelled. The
  /// check and the registration of the arrival are one step under the lock: a sleep that began
  /// between a caller's own check and this registration would otherwise be missed for good.
  private func nextSleep(for length: Duration?) async {
    let id = newID()
    await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let resumeAtOnce = lock.withLock { () -> Bool in
          if cancelledArrivals.remove(id) != nil || isSleepingLocked(for: length) { return true }
          arrivals[id] = continuation
          return false
        }
        if resumeAtOnce { continuation.resume() }
      }
    } onCancel: {
      let taken = lock.withLock { () -> CheckedContinuation<Void, Never>? in
        if let waiting = arrivals.removeValue(forKey: id) { return waiting }
        cancelledArrivals.insert(id)
        return nil
      }
      taken?.resume()
    }
  }
}

/// Lets a test wait until a fake has been called, without a real-time poll.
final class CallLatch: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  private var waiters: [(needed: Int, continuation: CheckedContinuation<Void, Never>)] = []

  func signal() {
    let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      count += 1
      let (done, pending) = waiters.partition { $0.needed <= count }
      waiters = pending
      return done.map(\.continuation)
    }
    ready.forEach { $0.resume() }
  }

  func untilCalled(_ needed: Int = 1) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let ready = lock.withLock { () -> Bool in
        if count >= needed { return true }
        waiters.append((needed, continuation))
        return false
      }
      if ready { continuation.resume() }
    }
  }
}

extension Array {
  fileprivate func partition(_ isIncluded: (Element) -> Bool) -> ([Element], [Element]) {
    var included: [Element] = []
    var rest: [Element] = []
    for element in self {
      if isIncluded(element) { included.append(element) } else { rest.append(element) }
    }
    return (included, rest)
  }
}
