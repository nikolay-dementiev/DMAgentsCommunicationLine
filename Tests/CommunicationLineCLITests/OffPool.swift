import Foundation

/// Runs blocking work on a thread of its own, never on the pool that serves the timers of every
/// test in the process.
func offPool<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
  await withCheckedContinuation { continuation in
    Thread.detachNewThread { continuation.resume(returning: work()) }
  }
}

/// The longest any wait for an event lasts. It only keeps a broken test from hanging: a slow
/// machine does not come near it, so it never decides a result.
let hangGuard: Double = 600

/// Whether `semaphore` is signalled within `seconds`, waiting on a thread of its own.
func signalled(_ semaphore: DispatchSemaphore, within seconds: Double = hangGuard) async -> Bool {
  await offPool { semaphore.wait(timeout: .now() + seconds) == .success }
}
