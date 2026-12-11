import Foundation

extension Process {
  /// `waitUntilExit` has been seen to hang after the child was already gone, so tests poll.
  public func pollUntilExit(seconds: Double = 30) {
    let deadline = Date().addingTimeInterval(seconds)
    while isRunning && Date() < deadline { usleep(5_000) }
  }
}
