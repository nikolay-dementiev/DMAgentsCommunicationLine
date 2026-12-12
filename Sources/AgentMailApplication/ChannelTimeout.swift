import Foundation

/// Races one channel call against a deadline. A call that ignores cancellation is abandoned:
/// the process is short-lived and one stuck channel must not stall the others.
enum ChannelTimeout {
  struct TimedOut: Error, CustomStringConvertible {
    let limit: Duration

    var description: String {
      let parts = limit.components
      let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
      return "timed out after \(String(format: "%g", seconds))s"
    }
  }

  private final class Once<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var cancelled = false
    private var tasks: [Task<Void, Never>] = []

    /// True when this call was the one that resumed the continuation.
    @discardableResult
    func resume(_ result: Result<Value, Error>) -> Bool {
      let taken = lock.withLock { () -> CheckedContinuation<Value, Error>? in
        defer { continuation = nil }
        return continuation
      }
      guard let taken else { return false }
      taken.resume(with: result)
      return true
    }

    /// The continuation may arrive after a cancel; it is then failed at once.
    func attach(_ next: CheckedContinuation<Value, Error>) {
      let alreadyCancelled = lock.withLock { () -> Bool in
        continuation = next
        return cancelled
      }
      if alreadyCancelled { resume(.failure(CancellationError())) }
    }

    func cancel() {
      let running = lock.withLock { () -> [Task<Void, Never>] in
        cancelled = true
        return tasks
      }
      running.forEach { $0.cancel() }
      resume(.failure(CancellationError()))
    }

    /// Registers the work and the timer; they are cancelled at once if the caller already gave up.
    func track(_ task: Task<Void, Never>) {
      let alreadyCancelled = lock.withLock { () -> Bool in
        tasks.append(task)
        return cancelled
      }
      if alreadyCancelled { task.cancel() }
    }

    func cancelTasks() {
      let running = lock.withLock { tasks }
      running.forEach { $0.cancel() }
    }
  }

  /// `sleep` times the limit; the waiter passes its own so a test can drive the limit by hand.
  static func run<Value: Sendable>(
    within limit: Duration,
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    _ operation: @escaping @Sendable () async throws -> Value
  ) async throws -> Value {
    let once = Once<Value>()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        once.attach(continuation)
        let work = Task {
          do {
            once.resume(.success(try await operation()))
          } catch {
            once.resume(.failure(error))
          }
          once.cancelTasks()
        }
        let timer = Task {
          do { try await sleep(limit) } catch { return }
          if once.resume(.failure(TimedOut(limit: limit))) { once.cancelTasks() }
        }
        once.track(work)
        once.track(timer)
      }
    } onCancel: {
      once.cancel()
    }
  }
}
