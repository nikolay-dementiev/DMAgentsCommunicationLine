import Foundation

/// The time that really passed since some fixed moment. It never goes back and it runs while the
/// machine sleeps.
public protocol ElapsedTimeSource {
  func elapsed() -> TimeInterval
}

/// The wall clock read once, at the start, plus the time that really passed since. Limits over a
/// window use it, so that setting the wall clock, forward or back, gives no room back. A
/// correction of the wall clock reaches it only when it is made anew.
public struct SteadyClock: WallClock {
  private let elapsed: any ElapsedTimeSource
  private let start: Date
  private let elapsedAtStart: TimeInterval

  public init(wall: any WallClock, elapsed: any ElapsedTimeSource) {
    self.elapsed = elapsed
    start = wall.now()
    elapsedAtStart = elapsed.elapsed()
  }

  public func now() -> Date {
    start + (elapsed.elapsed() - elapsedAtStart)
  }
}
