import Foundation

/// Runs blocking work (waiting on a child process, polling a file) on a thread of its own instead of
/// a thread of the Swift concurrency pool or of the shared dispatch pool, which a test of another
/// target can fill on purpose. The pool has about one thread per core; blocking all of
/// them freezes every timer in the process, so a test that measures a deadline fails for a reason
/// that has nothing to do with the code under test.
public enum OffPool {
  /// The same for work that cannot fail.
  public static func blocking<Value: Sendable>(
    _ work: @escaping @Sendable () -> Value
  ) async -> Value {
    await withTaskExecutorPreference(OwnThread()) { work() }
  }

  public static func run<Value: Sendable>(
    _ work: @escaping @Sendable () throws -> Value
  ) async throws -> Value {
    try await blocking { Result { try work() } }.get()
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

/// The longest any wait for an event lasts, in seconds. It only keeps a broken test from hanging:
/// a slow machine does not come near it, so it never decides a result.
public let hangGuard: Double = 600

/// Blocking primitives for code that already runs on a thread of its own (inside `OffPool.run` or
/// a detached thread). Calling them from the pool starves every timer of the test process.
public enum Blocking {
  public static func pause(milliseconds: Int) { usleep(UInt32(milliseconds) * 1000) }

  public static func pause(microseconds: Int) { usleep(UInt32(microseconds)) }

  /// Reads `handle` until end of file, passing each chunk on.
  public static func drain(_ handle: FileHandle, into sink: (Data) -> Void) {
    while true {
      let chunk = handle.availableData
      if chunk.isEmpty { break }
      sink(chunk)
    }
  }

  /// What a readability handler has to read now: it only runs when data is waiting, so this does
  /// not block.
  public static func available(_ handle: FileHandle) -> Data { handle.availableData }

  /// True when every member of `group` left within `seconds`.
  public static func join(_ group: DispatchGroup, seconds: Double) -> Bool {
    group.wait(timeout: .now() + seconds) == .success
  }

  /// True when the process ended within `seconds`. `waitUntilExit` has been seen to hang after
  /// the child was already gone, so the exit is polled.
  public static func waitForExit(_ process: Process, seconds: Double) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while process.isRunning && Date() < deadline { usleep(5_000) }
    return !process.isRunning
  }

  /// True once a client can connect to the unix socket at `path`. The file appears at `bind`,
  /// before `listen`, so its existence alone does not mean the service accepts clients.
  public static func socketAccepts(_ path: String) -> Bool {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return false }
    defer { close(descriptor) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8CString)
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return false }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      for (index, byte) in bytes.enumerated() { raw[index] = UInt8(bitPattern: byte) }
    }
    let length = socklen_t(MemoryLayout<sockaddr_un>.size)
    return withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, length) == 0 }
    }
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
    _ = waitForExit(child, seconds: hangGuard)
    return (outData, errBox.data)
  }

  /// Reads one pipe to the end, then waits for the child's exit.
  public static func collect(_ child: Process, out: Pipe) -> Data {
    let data = out.fileHandleForReading.readDataToEndOfFile()
    _ = waitForExit(child, seconds: hangGuard)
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
  within limit: Duration = .seconds(hangGuard), _ condition: @Sendable () async throws -> Bool
) async rethrows -> Bool {
  let clock = ContinuousClock()
  let deadline = clock.now + limit
  while clock.now < deadline {
    if try await condition() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return try await condition()
}
