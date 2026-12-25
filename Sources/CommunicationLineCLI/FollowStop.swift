import Foundation

/// What a stop signal and the loop of a follower tell each other: whether the run was asked to
/// stop, and whether a request of the run is under way.
final class FollowStop: @unchecked Sendable {
  private let lock = NSLock()
  private var asked = false
  private var underWay = false
  private var position: Int64 = 0
  private let ended = DispatchSemaphore(value: 0)
  private var status: Int32 = 0

  /// Sends one request of the run; nil, with nothing sent, once the run was asked to stop.
  func send<Answer>(after: Int64, _ request: () throws -> Answer) throws -> Answer? {
    let allowed = lock.withLock {
      underWay = !asked
      position = after
      return underWay
    }
    guard allowed else { return nil }
    defer { lock.withLock { underWay = false } }
    return try request()
  }

  var isAsked: Bool { lock.withLock { asked } }

  /// Stops any further request of the run.
  func ask() { lock.withLock { asked = true } }

  /// Whether a request of the run has no answer yet, and the position of the last one.
  var state: (underWay: Bool, position: Int64) { lock.withLock { (underWay, position) } }

  /// The signal has done its work; `status` is what the run returns if the process is still there.
  func finish(status: Int32) {
    lock.withLock { self.status = status }
    ended.signal()
  }

  func awaitTheEnd() -> Int32 {
    ended.wait()
    return lock.withLock { status }
  }
}
