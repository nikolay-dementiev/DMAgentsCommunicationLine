import Foundation

/// A reader that waits for a writer on a pipe would hang the test: after a while the pipe is given a
/// writer, and the test sees that it had to.
final class PipeRescue: @unchecked Sendable {
  private let lock = NSLock()
  private var finished = false
  private var needed = false
  private let queue = DispatchQueue(label: "pipe-rescue")

  init(_ pipe: String) {
    watch(pipe, after: .seconds(10))
  }

  private func watch(_ pipe: String, after delay: DispatchTimeInterval) {
    queue.asyncAfter(deadline: .now() + delay) { [self] in
      if lock.withLock({ finished }) { return }
      let writer = open(pipe, O_WRONLY | O_NONBLOCK)
      guard writer >= 0 else { return watch(pipe, after: .milliseconds(100)) }
      lock.withLock { needed = true }
      close(writer)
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
