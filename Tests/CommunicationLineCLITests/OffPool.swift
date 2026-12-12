import Foundation

/// Runs blocking work on a thread of its own, never on the pool that serves the timers of every
/// test in the process.
func offPool<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
  await withCheckedContinuation { continuation in
    Thread.detachNewThread { continuation.resume(returning: work()) }
  }
}

/// Whether `semaphore` is signalled within `seconds`, waiting on a thread of its own.
func signalled(_ semaphore: DispatchSemaphore, within seconds: Double) async -> Bool {
  await offPool { semaphore.wait(timeout: .now() + seconds) == .success }
}
