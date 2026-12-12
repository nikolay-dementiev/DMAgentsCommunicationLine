import Foundation

/// A reader that waits for a writer on a pipe would hang the test: after a while the pipe is given a
/// writer, and the test sees that it had to.
final class PipeRescue: @unchecked Sendable {
  private let lock = NSLock()
  private var finished = false
  private var needed = false

  init(_ pipe: String) {
    Thread.detachNewThread { [self] in
      Thread.sleep(forTimeInterval: 10)
      while !lock.withLock({ finished }) {
        let writer = open(pipe, O_WRONLY | O_NONBLOCK)
        if writer >= 0 {
          lock.withLock { needed = true }
          close(writer)
          return
        }
        Thread.sleep(forTimeInterval: 0.1)
      }
    }
  }

  /// Ends the watch. `true` when a reader had to be woken.
  func finish() -> Bool {
    lock.withLock {
      finished = true
      return needed
    }
  }
}
