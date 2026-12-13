import AgentMailApplication
import Foundation

public struct FoundationProcessRunner: ProcessRunner {
  public init() {}

  public func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: spec.executable)
    process.arguments = spec.arguments
    process.environment = spec.environment
    process.standardInput = FileHandle.nullDevice
    let outPipe = Pipe()
    let errPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = errPipe
    let out = StreamCapture(limit: spec.outputLimit)
    let err = StreamCapture(limit: spec.outputLimit)
    out.attach(to: outPipe.fileHandleForReading)
    err.attach(to: errPipe.fileHandleForReading)
    let exit = ExitSignal()
    process.terminationHandler = { _ in exit.fire() }
    do {
      try process.run()
    } catch {
      out.detach()
      err.detach()
      throw error
    }
    try? outPipe.fileHandleForWriting.close()
    try? errPipe.fileHandleForWriting.close()

    let deadline = DeadlineState()
    let timer = DeadlineThread(timeout: timeout, grace: .seconds(1)) {
      guard process.isRunning else { return }
      deadline.markTimedOut()
      process.terminate()
    } kill: {
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
    // A cancelled caller (the waiter being stopped) must never leave its child running.
    let handle = ChildHandle(process)
    await withTaskCancellationHandler {
      await exit.wait()
    } onCancel: {
      handle.stop()
    }
    timer.cancel()
    // A grandchild may keep a pipe open after the child is gone; wait briefly for end of file.
    // Detached, so that a cancelled caller does not cut the wait and call a whole answer partial.
    for _ in 0..<50 where !(out.reachedEnd && err.reachedEnd) {
      await Task.detached { try? await Task.sleep(for: .milliseconds(10)) }.value
    }
    // Without the end of a stream there may be more to come, so what was read counts as cut.
    let ended = out.reachedEnd && err.reachedEnd
    out.detach()
    err.detach()
    return ProcessResult(
      status: process.terminationStatus, stdout: out.data, stderr: err.data,
      timedOut: deadline.timedOut, truncated: out.truncated || err.truncated || !ended)
  }
}

private final class StreamCapture: @unchecked Sendable {
  private let lock = NSLock()
  private let limit: Int
  private var buffer = Data()
  private var dropped = false
  private var ended = false
  private var handle: FileHandle?

  init(limit: Int) { self.limit = limit }

  func attach(to handle: FileHandle) {
    self.handle = handle
    handle.readabilityHandler = { [weak self] file in
      let chunk = file.availableData
      self?.receive(chunk)
    }
  }

  private func receive(_ chunk: Data) {
    lock.lock()
    defer { lock.unlock() }
    if chunk.isEmpty {
      ended = true
      handle?.readabilityHandler = nil
      return
    }
    let room = limit - buffer.count
    if chunk.count > room { dropped = true }
    if room > 0 { buffer.append(chunk.prefix(room)) }
  }

  func detach() {
    lock.lock()
    defer { lock.unlock() }
    handle?.readabilityHandler = nil
    try? handle?.close()
    handle = nil
  }

  var data: Data { lock.withLock { buffer } }
  var truncated: Bool { lock.withLock { dropped } }
  var reachedEnd: Bool { lock.withLock { ended } }
}

private final class ChildHandle: @unchecked Sendable {
  private let process: Process

  init(_ process: Process) { self.process = process }

  /// SIGTERM now, SIGKILL after one second when it is still there.
  func stop() {
    guard process.isRunning else { return }
    let pid = process.processIdentifier
    process.terminate()
    Thread.detachNewThread { [process] in
      Thread.sleep(forTimeInterval: 1)
      if process.isRunning { kill(pid, SIGKILL) }
    }
  }
}

/// Ends a child at its deadline: `expire` (SIGTERM) at the timeout, `kill` after the grace period.
/// It runs on a thread of its own, so a busy concurrency pool or dispatch pool cannot delay the
/// deadline of a child that must be stopped.
private final class DeadlineThread: @unchecked Sendable {
  private let cancelled = DispatchSemaphore(value: 0)

  init(
    timeout: Duration, grace: Duration, expire: @escaping @Sendable () -> Void,
    kill: @escaping @Sendable () -> Void
  ) {
    Thread.detachNewThread { [cancelled] in
      guard cancelled.wait(timeout: .now() + timeout.seconds) == .timedOut else { return }
      expire()
      guard cancelled.wait(timeout: .now() + grace.seconds) == .timedOut else { return }
      kill()
    }
  }

  func cancel() { cancelled.signal() }
}

extension Duration {
  fileprivate var seconds: Double {
    Double(components.seconds) + Double(components.attoseconds) / 1e18
  }
}

private final class DeadlineState: @unchecked Sendable {
  private let lock = NSLock()
  private var flag = false
  func markTimedOut() { lock.withLock { flag = true } }
  var timedOut: Bool { lock.withLock { flag } }
}

private final class ExitSignal: @unchecked Sendable {
  private let lock = NSLock()
  private var fired = false
  private var continuation: CheckedContinuation<Void, Never>?

  func fire() {
    lock.lock()
    fired = true
    let waiting = continuation
    continuation = nil
    lock.unlock()
    waiting?.resume()
  }

  func wait() async {
    await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
      lock.lock()
      if fired {
        lock.unlock()
        next.resume()
      } else {
        continuation = next
        lock.unlock()
      }
    }
  }
}
