import Foundation

/// The time that really passed since some fixed moment. It never goes back and it runs while the
/// machine sleeps.
public protocol ElapsedTimeSource {
  func elapsed() -> TimeInterval
}

/// The wall clock, held back when it jumps forward: never later than "what it said at the start
/// plus the time that really passed". Limits over a window use it, so that a clock that jumps gives
/// no room back. A clock that is set back is believed, and what was written before the jump then
/// lies in the future, where it still counts.
public struct BoundedClock: WallClock {
  private let wall: any WallClock
  private let elapsed: any ElapsedTimeSource
  private let start: Date
  private let elapsedAtStart: TimeInterval

  public init(wall: any WallClock, elapsed: any ElapsedTimeSource) {
    self.wall = wall
    self.elapsed = elapsed
    start = wall.now()
    elapsedAtStart = elapsed.elapsed()
  }

  public func now() -> Date {
    min(wall.now(), start + (elapsed.elapsed() - elapsedAtStart))
  }
}
