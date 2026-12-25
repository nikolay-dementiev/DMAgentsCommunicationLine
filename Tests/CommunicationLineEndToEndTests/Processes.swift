import Darwin
import Foundation

enum ProcessError: Error {
  case executableNotFound(String)
  case didNotStart(String)
}

/// The built executables sit next to the test bundle, whose path the test runner is given.
func builtExecutable(_ name: String) throws -> URL {
  let candidates = CommandLine.arguments + Bundle.allBundles.map(\.bundlePath)
  for argument in candidates where argument.contains(".xctest") {
    var url = URL(fileURLWithPath: argument)
    while url.pathExtension != "xctest", url.path != "/" { url.deleteLastPathComponent() }
    let candidate = url.deletingLastPathComponent().appendingPathComponent(name)
    if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
  }
  throw ProcessError.executableNotFound(name)
}

/// Runs blocking work on a thread of its own. The Swift concurrency pool has about one thread per
/// core; waiting on a child process there freezes every timer of the test process. The shared
/// dispatch pool is no place either: one test of the service target fills it on purpose, and the
/// test targets run in one process.
func offPool<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
  let once = SingleRun(work)
  // What `work` holds is let go before the caller goes on. It may be the last reference to a
  // home with a running service, and the process may end right after.
  return await withTaskExecutorPreference(OwnThread()) { once.run() }
}

/// Runs each job on a thread made for it. As the preference of a task it keeps that task, so that
/// what the work records belongs to the test that started it.
private final class OwnThread: TaskExecutor {
  func enqueue(_ job: consuming ExecutorJob) {
    let job = UnownedJob(job)
    Thread.detachNewThread { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
  }
}

private final class SingleRun<Value>: @unchecked Sendable {
  private var work: (@Sendable () -> Value)?

  init(_ work: @escaping @Sendable () -> Value) { self.work = work }

  /// Runs the work and drops it. Called once, by one thread.
  func run() -> Value {
    defer { work = nil }
    // Set by the initializer and dropped only here.
    return work!()
  }
}

func offPool<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws
  -> Value
{
  try await offPool { Result { try work() } }.get()
}

/// `body` for each element, one after the other: a closure of `map` cannot suspend.
func sequentially<Element, Value>(
  _ elements: some Sequence<Element>, _ body: (Element) async throws -> Value
) async throws -> [Value] {
  var values: [Value] = []
  for element in elements { values.append(try await body(element)) }
  return values
}

/// The longest any wait for an event lasts. It only keeps a broken test from hanging: a slow
/// machine does not come near it, so it never decides a result.
let hangGuard: Double = 600

/// A running child with its captured output.
final class Child: @unchecked Sendable {
  let process = Process()
  private let lock = NSLock()
  fileprivate var out = Data()
  fileprivate var err = Data()
  private let finished = DispatchSemaphore(value: 0)
  private let readers = DispatchGroup()
  private let stdoutPipe = Pipe()
  private let stderrPipe = Pipe()
  private let stdinPipe = Pipe()

  var standardOutput: String { lock.withLock { String(decoding: out, as: UTF8.self) } }
  var standardError: String { lock.withLock { String(decoding: err, as: UTF8.self) } }
  var identifier: Int32 { process.processIdentifier }

  /// Starts `executable` with `arguments`; `input` is written to standard input, then it is closed.
  /// `environment` replaces the environment of the caller when given.
  init(
    _ executable: URL, _ arguments: [String], input: String = "",
    environment: [String: String]? = nil,
    directory: URL? = nil
  ) throws {
    try HostCommandGuard.check(arguments)
    // Foundation raises an exception, which ends the whole test process, for a directory that is
    // not a folder path.
    if let directory {
      var isFolder: ObjCBool = false
      guard directory.isFileURL, !directory.path.isEmpty,
        FileManager.default.fileExists(atPath: directory.path, isDirectory: &isFolder),
        isFolder.boolValue
      else { throw ProcessError.didNotStart("the working directory is not a folder: \(directory)") }
    }
    process.executableURL = executable
    process.arguments = arguments
    process.currentDirectoryURL = directory
    if let environment { process.environment = environment }
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    process.standardInput = stdinPipe
    drain(stdoutPipe, into: \.out)
    drain(stderrPipe, into: \.err)
    process.terminationHandler = { [finished] _ in finished.signal() }
    try process.run()
    stdinPipe.fileHandleForWriting.write(Data(input.utf8))
    try? stdinPipe.fileHandleForWriting.close()
  }

  /// Reads a pipe to its end on its own thread, so no output is lost when the child exits first.
  private func drain(_ pipe: Pipe, into buffer: ReferenceWritableKeyPath<Child, Data>) {
    let handle = pipe.fileHandleForReading
    nonisolated(unsafe) let target = buffer
    readers.enter()
    Thread.detachNewThread { [self] in
      while true {
        let chunk = handle.availableData
        if chunk.isEmpty { break }
        lock.withLock { self[keyPath: target].append(chunk) }
      }
      readers.leave()
    }
  }

  /// The exit status once the child has ended and all it wrote is read; nil when it is still
  /// running after `seconds`.
  func waitForExit(seconds: TimeInterval = hangGuard) -> Int32? {
    guard finished.wait(timeout: .now() + seconds) == .success else { return nil }
    finished.signal()
    // Both output pipes reach their end once the child is gone; wait for what it wrote.
    guard readers.wait(timeout: .now() + hangGuard) == .success else { return nil }
    return process.terminationStatus
  }

  func waitForExit(seconds: TimeInterval = hangGuard) async -> Int32? {
    await offPool { self.waitForExit(seconds: seconds) }
  }

  var isRunning: Bool { process.isRunning }

  /// SIGTERM, as a supervisor would send.
  func terminate() { process.terminate() }
}

/// A temporary folder with a short path, removed when the object goes away.
final class ShortFolder {
  let url: URL

  init() {
    url = URL(
      fileURLWithPath: "/tmp/cle-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
  }

  /// A folder that cannot be removed is said so on standard error, with the reason: a silent
  /// failure here is how a test home was once left behind in the temporary folder for good.
  deinit {
    do { try FileManager.default.removeItem(at: url) } catch let error as CocoaError
      where error.code == .fileNoSuchFile
    {
      // Already gone: a test that cleans up itself.
    } catch {
      FileHandle.standardError.write(
        Data("ShortFolder: could not remove \(url.path): \(error)\n".utf8))
    }
  }

  var path: String { url.path }
}

/// Pauses the calling thread. Only for code that runs on a thread of its own (inside `offPool` or a
/// detached thread); on the pool it would hold back every timer of the test process.
func pause(milliseconds: Int) { usleep(UInt32(milliseconds) * 1000) }

/// True once a client can connect to the unix socket at `path`. The file appears at `bind`, before
/// `listen`, so its existence alone does not mean the service accepts clients.
func socketAccepts(_ path: String) -> Bool {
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

/// Waits for `work` on the calling thread. Only for a thread that `offPool` started: there the
/// wait holds no thread of the pool that `work` needs.
func awaited<Value: Sendable>(_ work: @escaping @Sendable () async -> Value) -> Value {
  let done = DispatchSemaphore(value: 0)
  let box = AwaitedBox<Value>()
  Task.detached {
    box.value = await work()
    done.signal()
  }
  done.wait()
  // The signal comes after the value is set.
  return box.value!
}

private final class AwaitedBox<Value>: @unchecked Sendable {
  var value: Value?
}
