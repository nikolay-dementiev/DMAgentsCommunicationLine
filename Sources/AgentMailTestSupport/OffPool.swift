import Foundation

/// Runs blocking work (waiting on a child process, polling a file) on a dispatch thread instead of
/// a thread of the Swift concurrency pool. The pool has about one thread per core; blocking all of
/// them freezes every timer in the process, so a test that measures a deadline fails for a reason
/// that has nothing to do with the code under test.
public enum OffPool {
  public static func run<Value: Sendable>(
    _ work: @escaping @Sendable () throws -> Value
  ) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global().async {
        continuation.resume(with: Result { try work() })
      }
    }
  }
}
