import Foundation
import Testing

private final class Held: Sendable {}

/// A home and its service go away when the last reference to their object does. A helper thread
/// that still holds one while the test process exits leaves the service running.
struct OffPoolTests {
  @Test func test_whatTheWorkHeld_isLetGoBeforeTheWaitEnds() async {
    var late = 0
    for _ in 0..<2000 {
      var held: Held? = Held()
      weak let seen = held
      await offPool { [held] in _ = held }
      held = nil
      if seen != nil { late += 1 }
    }

    #expect(late == 0, "still held after the wait ended, \(late) times")
  }
}
