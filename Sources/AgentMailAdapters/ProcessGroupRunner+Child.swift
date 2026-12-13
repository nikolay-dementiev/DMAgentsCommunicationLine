import Darwin
import Foundation

/// One running child: its deadline, its cancellation and its exit status.
final class ChildState: @unchecked Sendable {
  private let child: pid_t
  private let exited = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var isReaped = false
  private var expired = false

  init(_ child: pid_t) { self.child = child }

  var timedOut: Bool { lock.withLock { expired } }

  /// Ends the group while its leader is still ours to signal.
  func stop() {
    lock.withLock { if !isReaped { kill(-child, SIGKILL) } }
  }

  /// Blocks until the child has ended or the deadline passed; returns its status, 128 plus the
  /// signal when a signal ended it. Call once, on a thread that may block.
  func wait(timeout: Duration, groups: ProcessGroups) -> Int32 {
    let seconds =
      Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
    Thread.detachNewThread { [child, exited] in
      // Leaves the child unreaped, so its group number stays ours until `finish`.
      var info = siginfo_t()
      while waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) != 0, errno == EINTR {}
      exited.signal()
    }
    if exited.wait(timeout: .now() + seconds) == .timedOut {
      lock.withLock { expired = true }
      stop()
      exited.wait()
    }
    lock.lock()
    isReaped = true
    lock.unlock()
    groups.finish(child)
    var status: Int32 = 0
    while waitpid(child, &status, 0) < 0 {
      guard errno == EINTR else { return -1 }
    }
    let signal = status & 0x7f
    return signal == 0 ? (status >> 8) & 0xff : 128 + signal
  }
}

/// Reads a pipe to its end on a thread of its own, keeping at most `limit` bytes.
final class PipeReader: @unchecked Sendable {
  private let lock = NSLock()
  private let ended = DispatchSemaphore(value: 0)
  private var buffer = Data()
  private var dropped = false

  init(_ descriptor: Int32, limit: Int) {
    Thread.detachNewThread { [self] in
      var chunk = [UInt8](repeating: 0, count: 65_536)
      while true {
        let count = read(descriptor, &chunk, chunk.count)
        if count < 0, errno == EINTR { continue }
        if count <= 0 {
          if count < 0 { lock.withLock { dropped = true } }
          break
        }
        lock.withLock {
          let room = max(0, limit - buffer.count)
          if count > room { dropped = true }
          buffer.append(contentsOf: chunk.prefix(min(count, room)))
        }
      }
      close(descriptor)
      ended.signal()
    }
  }

  /// False when the pipe was still open at `end`.
  func wait(until end: Date) -> Bool {
    ended.wait(timeout: .now() + max(0, end.timeIntervalSinceNow)) == .success
  }

  var data: Data { lock.withLock { buffer } }
  var cut: Bool { lock.withLock { dropped } }
}
