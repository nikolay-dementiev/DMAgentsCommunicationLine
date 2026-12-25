import CommunicationLineApplication
import CommunicationLineDomain
import Foundation

/// Runs blocking work on a thread of its own. The Swift concurrency pool has about one thread per
/// core, and a test that waits there for a deadline holds back every timer of the test process,
/// including the deadlines other tests measure. The shared dispatch pool is no place either: one
/// test of this target fills it on purpose.
func offPool<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
  await withTaskExecutorPreference(OwnThread()) { work() }
}

func offPool<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws
  -> Value
{
  try await offPool { Result { try work() } }.get()
}

/// The longest any wait for an event lasts. It only keeps a broken test from hanging: a slow
/// machine does not come near it, so it never decides a result.
let hangGuard: Double = 600

/// Whether `semaphore` is signalled within `seconds`, waiting on a dispatch thread.
func signalled(_ semaphore: DispatchSemaphore, within seconds: Double = hangGuard) async -> Bool {
  await offPool { semaphore.wait(timeout: .now() + seconds) == .success }
}

extension MessageService {
  /// `wait` on a thread of its own: a parked wait can last as long as its timeout.
  func waiting(
    token: CredentialToken, timeout: TimeInterval?, cancellation: WaitCancellation? = nil
  ) async throws -> WaitResult {
    nonisolated(unsafe) let service = self
    return try await offPool {
      try service.wait(token: token, timeout: timeout, cancellation: cancellation)
    }
  }
}

/// Runs `body` once per index on `count` threads of their own, all released together, and returns
/// when every one has finished. It is real parallelism that does not depend on the dispatch pool
/// having a free worker.
func onThreads(_ count: Int, _ body: @escaping @Sendable (Int) -> Void) async {
  await offPool {
    let start = DispatchSemaphore(value: 0)
    let done = DispatchGroup()
    for index in 0..<count {
      done.enter()
      Thread.detachNewThread {
        start.wait()
        body(index)
        done.leave()
      }
    }
    for _ in 0..<count { start.signal() }
    done.wait()
  }
}

/// Runs each job on a thread made for it. As the preference of a task it keeps that task, so that
/// what the work records belongs to the test that started it.
private final class OwnThread: TaskExecutor {
  func enqueue(_ job: consuming ExecutorJob) {
    let job = UnownedJob(job)
    Thread.detachNewThread { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
  }
}
