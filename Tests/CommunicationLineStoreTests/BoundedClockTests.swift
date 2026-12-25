import CommunicationLineDomain
import Foundation
import Testing

struct BoundedClockTests {
  private final class Hand: WallClock, ElapsedTimeSource {
    var instant = Date(timeIntervalSince1970: 1_000_000)
    var passed: TimeInterval = 500
    func now() -> Date { instant }
    func elapsed() -> TimeInterval { passed }
  }

  private let hand = Hand()

  @Test func test_aClockThatAgreesWithTheTimePassed_isBelieved() {
    let clock = BoundedClock(wall: hand, elapsed: hand)
    hand.instant += 60
    hand.passed += 60

    #expect(clock.now() == hand.instant, "both moved a minute")
  }

  @Test func test_aJumpForward_givesOnlyTheTimeThatPassed() {
    let start = hand.instant
    let clock = BoundedClock(wall: hand, elapsed: hand)
    hand.instant += 86_400
    hand.passed += 10

    #expect(clock.now() == start + 10, "a day on the wall, ten seconds in truth")
  }

  @Test func test_aClockSetBack_isBelieved() {
    let clock = BoundedClock(wall: hand, elapsed: hand)
    hand.instant -= 3600
    hand.passed += 10

    #expect(clock.now() == hand.instant, "the smaller of the two")
  }
}
