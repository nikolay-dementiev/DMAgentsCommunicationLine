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
    let timer = Task {
      do { try await Task.sleep(for: timeout) } catch { return }
      guard process.isRunning else { return }
      deadline.markTimedOut()
      process.terminate()
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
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
    for _ in 0..<50 where !(out.reachedEnd && err.reachedEnd) {
      try? await Task.sleep(for: .milliseconds(10))
    }
    out.detach()
    err.detach()
    return ProcessResult(
      status: process.terminationStatus, stdout: out.data, stderr: err.data,
      timedOut: deadline.timedOut, truncated: out.truncated || err.truncated)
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
    DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [process] in
      if process.isRunning { kill(pid, SIGKILL) }
    }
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
