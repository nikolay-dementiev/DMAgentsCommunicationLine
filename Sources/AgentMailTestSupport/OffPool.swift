import Foundation

/// Runs blocking work (waiting on a child process, polling a file) on a thread of its own instead of
/// a thread of the Swift concurrency pool or of the shared dispatch pool, which a test of another
/// target can fill on purpose. The pool has about one thread per core; blocking all of
/// them freezes every timer in the process, so a test that measures a deadline fails for a reason
/// that has nothing to do with the code under test.
public enum OffPool {
  public static func run<Value: Sendable>(
    _ work: @escaping @Sendable () throws -> Value
  ) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      Thread.detachNewThread {
        continuation.resume(with: Result { try work() })
      }
    }
  }
}

/// Blocking primitives for code that already runs on a thread of its own (inside `OffPool.run` or
/// a detached thread). Calling them from the pool starves every timer of the test process.
public enum Blocking {
  public static func pause(milliseconds: Int) { usleep(UInt32(milliseconds) * 1000) }

  /// True when the process ended within `seconds`. `waitUntilExit` has been seen to hang after
  /// the child was already gone, so the exit is polled.
  public static func waitForExit(_ process: Process, seconds: Double) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while process.isRunning && Date() < deadline { usleep(5_000) }
    return !process.isRunning
  }

  /// Reads both pipes of a started child to the end at once (a child that fills one while the
  /// other is read would block), then waits for its exit.
  public static func collect(_ child: Process, out: Pipe, err: Pipe) -> (out: Data, err: Data) {
    let errBox = DataBox()
    let errThread = Thread {
      errBox.set(err.fileHandleForReading.readDataToEndOfFile())
      errBox.done.signal()
    }
    errThread.start()
    let outData = out.fileHandleForReading.readDataToEndOfFile()
    errBox.done.wait()
    _ = waitForExit(child, seconds: 30)
    return (outData, errBox.data)
  }

  /// Reads one pipe to the end, then waits for the child's exit.
  public static func collect(_ child: Process, out: Pipe) -> Data {
    let data = out.fileHandleForReading.readDataToEndOfFile()
    _ = waitForExit(child, seconds: 30)
    return data
  }
}

private final class DataBox: @unchecked Sendable {
  let done = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var stored = Data()
  func set(_ data: Data) { lock.withLock { stored = data } }
  var data: Data { lock.withLock { stored } }
}

/// Polls an async condition without blocking a thread; false when `limit` passes first.
public func eventually(
  within limit: Duration = .seconds(30), _ condition: @Sendable () async throws -> Bool
) async rethrows -> Bool {
  let clock = ContinuousClock()
  let deadline = clock.now + limit
  while clock.now < deadline {
    if try await condition() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return try await condition()
}
