import AgentMailWakeState
import Foundation
import Testing

/// Drives `WakeDecision` one agent at a time on a clock the test sets.
private struct Sim {
  var state = AgentState()
  static let start = Date(timeIntervalSince1970: 1_800_000_000)

  mutating func tick(
    _ seconds: TimeInterval, pending: [String: Int] = ["commline": 1],
    delivery: Delivery = .nothing, paused: Bool = false, slept: Bool = false,
    sessionEnded: Bool = false, starting: Bool = false
  ) -> WakeAction {
    let observation = AgentObservation(
      pending: pending, delivery: delivery, paused: paused, sessionEnded: sessionEnded,
      starting: starting)
    let now = Self.start.addingTimeInterval(seconds)
    let (action, next) = WakeDecision.decide(observation, state: state, now: now, slept: slept)
    state = next
    return action
  }

  static func turn(_ seconds: TimeInterval) -> Delivery {
    .turnEnd(reportedAt: start.addingTimeInterval(seconds))
  }
}

struct WakeDecisionTests {
  @Test func test_whileASessionIsAboutToBeWoken_theNoticeWaits_andNoLongerThanThat() {
    var sim = Sim()
    _ = sim.tick(0, starting: true)

    #expect(sim.tick(600, starting: true) == .none, "kept back past the grace")
    #expect(sim.tick(601) == .notify, "told at once when nothing is about to wake it")
    #expect(sim.tick(601 + 1800, starting: true) == .none, "a reminder waits too")
    #expect(sim.tick(601 + 1801) == .remind, "and comes when the waking is over")
  }

  @Test func test_mailThatNothingDelivers_isToldOnceItHasWaitedTheGrace() {
    var sim = Sim()

    #expect(sim.tick(0) == .none, "just seen")
    #expect(sim.tick(119) == .none, "one second short of the grace")
    #expect(sim.tick(120) == .notify, "the grace is over")
    #expect(sim.tick(121) == .none, "told once")
  }

  @Test func test_afterTheNotice_aReminderComesEveryInterval_threeTimes_thenSilence() {
    var sim = Sim()
    _ = sim.tick(0)
    #expect(sim.tick(120) == .notify, "the notice")

    #expect(sim.tick(120 + 1799) == .none, "not yet")
    #expect(sim.tick(120 + 1800) == .remind, "first reminder")
    #expect(sim.tick(120 + 3600) == .remind, "second reminder")
    #expect(sim.tick(120 + 5400) == .remind, "third reminder")
    #expect(sim.tick(120 + 7200) == .none, "no fourth")
    #expect(sim.tick(120 + 90_000) == .none, "silence for as long as the mail waits")
  }

  @Test func test_aParkedWaiter_andAFreshHookedTurn_needNoNotice() {
    var sim = Sim()

    #expect(sim.tick(0, delivery: .wakes) == .none, "a parked waiter")
    #expect(sim.tick(500, delivery: .wakes) == .none, "still parked")
    #expect(sim.tick(900, delivery: Sim.turn(800)) == .none, "mid-turn with a stop hook")
    #expect(sim.tick(5000, delivery: Sim.turn(800)) == .none, "a turn of over an hour is a turn")
  }

  @Test func test_aHookedTurnOlderThanTheLimit_isTakenAsEnded() {
    var sim = Sim()
    let reported = Sim.turn(0)

    #expect(sim.tick(WakeLimits.staleTurn - 10, delivery: reported) == .none, "still fresh")
    #expect(
      sim.tick(WakeLimits.staleTurn + 1, delivery: reported) == .none, "stale, the grace starts")
    #expect(
      sim.tick(WakeLimits.staleTurn + 1 + WakeLimits.grace, delivery: reported) == .notify,
      "a prompt nobody sees does not hide mail for ever")
  }

  @Test func test_aTurnReportedFarInTheFuture_isTakenAsEnded() {
    var sim = Sim()
    // The clock was a day ahead when the client reported, and has been set right since.
    let reported = Sim.turn(86_400)

    #expect(sim.tick(0, delivery: reported) == .none, "the grace starts")
    #expect(
      sim.tick(WakeLimits.grace, delivery: reported) == .notify,
      "a report from the future is not a reason to stay silent for a day")
  }

  @Test(arguments: [(60.0, WakeAction.none), (61.0, WakeAction.notify)])
  func test_aReportAheadOfTheClock_isFreshForAMinuteAndNoLonger(
    ahead: TimeInterval, expected: WakeAction
  ) {
    var sim = Sim()
    _ = sim.tick(0)

    // The grace is over at this tick: only a fresh turn keeps the notice back.
    let reported = Sim.turn(WakeLimits.grace + ahead)

    #expect(
      sim.tick(WakeLimits.grace, delivery: reported) == expected, "\(ahead) s ahead of the clock")
  }

  @Test func test_whenTheGraceRestarts_afterAWakeOrATurn() {
    var sim = Sim()
    _ = sim.tick(0)
    _ = sim.tick(100, delivery: .wakes)

    #expect(sim.tick(101, delivery: Sim.turn(50)) == .none, "the waiter parked, then a turn")
    #expect(sim.tick(150) == .none, "a fresh grace from the first time it is unreachable")
    #expect(sim.tick(150 + 119) == .none, "short of the grace again")
  }

  @Test func test_aSessionJustWokenByItsWaiter_isGivenTheLongGrace() {
    var sim = Sim()
    _ = sim.tick(0, delivery: .wakes)

    #expect(sim.tick(60) == .none, "the waiter ended with mail: the agent is reading it")
    #expect(sim.tick(60 + WakeLimits.wokenWait - 1) == .none, "still within the long wait")
    #expect(
      sim.tick(60 + WakeLimits.wokenWait) == .notify, "half an hour of silence is not reading")
  }

  @Test func test_aSessionThatReportedItEnded_isOnlyGivenTheNormalGrace() {
    var sim = Sim()
    _ = sim.tick(0, delivery: .wakes)

    #expect(sim.tick(60, sessionEnded: true) == .none, "the waiter ended with the session")
    #expect(sim.tick(60 + WakeLimits.grace) == .notify, "nobody reads: the normal grace is enough")
  }

  @Test func test_aWokenAgentThatHandledItsMail_isGivenTheWaitForTheNextMailToo() {
    var sim = Sim()
    _ = sim.tick(0, pending: ["commline": 0], delivery: .wakes)
    _ = sim.tick(60, pending: ["commline": 0])

    #expect(sim.tick(300) == .none, "new mail soon after the wake")
    #expect(sim.tick(300 + WakeLimits.grace) == .none, "the grace alone is not enough")
    #expect(sim.tick(60 + WakeLimits.wokenWait) == .notify, "half an hour from the wake")
  }

  @Test func test_aReminderThatIsDue_waitsForTheGraceAfterATurnToo() {
    var sim = Sim()
    _ = sim.tick(0)
    #expect(sim.tick(120) == .notify, "told")
    _ = sim.tick(120 + WakeLimits.reminderInterval - 60, delivery: Sim.turn(120 + 1740))

    #expect(sim.tick(120 + WakeLimits.reminderInterval) == .none, "due, but a turn just ended")
    #expect(
      sim.tick(120 + WakeLimits.reminderInterval + WakeLimits.grace) == .remind,
      "after the grace")
  }

  @Test func test_aWaiterThatWasNeverSeenParked_getsTheNormalGrace() {
    var sim = Sim()
    _ = sim.tick(0, pending: ["commline": 0])

    #expect(sim.tick(60) == .none, "mail arrives")
    #expect(sim.tick(60 + WakeLimits.grace) == .notify, "the normal grace")
  }

  @Test func test_newMailAfterTheRemindersRanOut_isANewBatch() {
    var sim = Sim()
    _ = sim.tick(0)
    _ = sim.tick(120)
    for step in 1...3 { _ = sim.tick(120 + Double(step) * 1800) }

    #expect(sim.tick(20_000, pending: ["commline": 2]) == .none, "rose: its own grace first")
    #expect(sim.tick(20_000 + WakeLimits.grace, pending: ["commline": 2]) == .notify, "news")
    #expect(
      sim.tick(20_000 + WakeLimits.grace + 1800, pending: ["commline": 2]) == .remind,
      "the series starts again")
  }

  @Test func test_twoHandledAndOneNew_isNews_becauseTheNoticedCountFollowsTheCountDown() {
    var sim = Sim()
    _ = sim.tick(0, pending: ["commline": 3])
    #expect(sim.tick(120, pending: ["commline": 3]) == .notify, "three waiting")

    #expect(sim.tick(200, pending: ["commline": 1]) == .none, "two handled")
    #expect(sim.tick(2000, pending: ["commline": 2]) == .none, "one new: its grace")
    #expect(
      sim.tick(2000 + WakeLimits.grace, pending: ["commline": 2]) == .notify,
      "2 is above the 1 known, although below the 3 of the notice")
  }

  @Test func test_mailInAnotherSource_isNews_whileTheOtherCountIsLarger() {
    var sim = Sim()
    _ = sim.tick(0, pending: ["commline": 3])
    _ = sim.tick(120, pending: ["commline": 3])

    #expect(sim.tick(2000, pending: ["commline": 3, "file": 1]) == .none, "its grace")
    #expect(
      sim.tick(2000 + WakeLimits.grace, pending: ["commline": 3, "file": 1]) == .notify,
      "a new batch is seen for each source by itself")
  }

  @Test func test_aPausedAgent_isSkipped_andStartsAgainAfterTheGraceOnResume() {
    var sim = Sim()
    _ = sim.tick(0)

    #expect(sim.tick(500, paused: true) == .none, "paused")
    #expect(sim.tick(900, paused: true) == .none, "still paused")
    #expect(sim.tick(1000) == .none, "resumed: the grace starts now")
    #expect(sim.tick(1000 + WakeLimits.grace) == .notify, "told after it")
  }

  @Test func test_nothingPending_endsTheEpoch() {
    var sim = Sim()
    _ = sim.tick(0)
    _ = sim.tick(120)

    #expect(sim.tick(500, pending: ["commline": 0]) == .none, "all handled")
    #expect(sim.tick(600) == .none, "new mail")
    #expect(sim.tick(600 + WakeLimits.grace) == .notify, "told again as a new epoch")
  }

  @Test func test_aSleep_restartsTheGraceOfAnAgentNotYetToldOnly() {
    var sim = Sim()
    _ = sim.tick(0)
    #expect(sim.tick(10_000, slept: true) == .none, "the clock jumped: not told for a nap")
    #expect(sim.tick(10_000 + WakeLimits.grace) == .notify, "told a grace after waking")

    var told = Sim()
    _ = told.tick(0)
    _ = told.tick(120)
    #expect(told.tick(120 + 1800, slept: true) == .remind, "a told agent keeps its schedule")
  }

  @Test func test_aTimeInTheFuture_isDroppedWhenTheClockWentBack() {
    var sim = Sim()
    _ = sim.tick(10_000)
    _ = sim.tick(10_120)

    #expect(sim.tick(100) == .none, "the clock is far behind the notice")
    #expect(
      sim.tick(100 + WakeLimits.reminderInterval) == .remind, "the schedule restarts from now")
  }
}
