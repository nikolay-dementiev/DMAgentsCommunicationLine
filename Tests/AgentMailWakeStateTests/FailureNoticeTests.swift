import AgentMailWakeState
import Foundation
import Testing

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let wording = Wording(timeZone: TimeZone(identifier: "UTC") ?? .current)

private func tick(
  _ state: WakeState, at seconds: TimeInterval, failing: Set<String>, silenced: Bool = false
) -> (WakeNotice?, WakeState) {
  WakePlanner.plan(
    rows: [], state: state, now: start.addingTimeInterval(seconds), detail: .names,
    wording: wording, failing: failing, failuresSilenced: silenced)
}

struct FailureNoticeTests {
  @Test func test_afterAnHourOfFailure_thePersonIsToldOnce_withAFixedText() {
    var state = WakeState()
    state = tick(state, at: 0, failing: ["commline:f"]).1
    let early = tick(state, at: 3599, failing: ["commline:f"])
    let due = tick(early.1, at: 3600, failing: ["commline:f"])
    let after = tick(due.1, at: 7200, failing: ["commline:f"])

    #expect(early.0 == nil, "not yet an hour")
    #expect(due.0?.title == "Mail notifications are not working", "the fixed title")
    #expect(due.0?.body.contains("mail-wake status") == true, "it says where to look")
    #expect(due.0?.body.contains("commline:f") == false, "it names no source")
    #expect(after.0 == nil, "once per episode")
    #expect(due.1.notificationTimes.count == 1, "it counts toward the hourly limit")
  }

  @Test func test_aSourceThatWorkedAgain_startsAFreshEpisode() {
    var state = tick(WakeState(), at: 0, failing: ["s"]).1
    state = tick(state, at: 3600, failing: ["s"]).1
    state = tick(state, at: 3700, failing: []).1
    state = tick(state, at: 3800, failing: ["s"]).1
    let early = tick(state, at: 3800 + 3599, failing: ["s"])
    let due = tick(early.1, at: 3800 + 3600, failing: ["s"])

    #expect(state.failures["s"]?.told == false, "the new episode is not told")
    #expect(early.0 == nil, "its hour has not passed")
    #expect(due.0 != nil, "a new episode is told once again")
  }

  @Test func test_aSilencedNotice_isNotMarkedTold_andComesWhenTheSilenceEnds() {
    var state = tick(WakeState(), at: 0, failing: ["s"]).1
    let silent = tick(state, at: 4000, failing: ["s"], silenced: true)
    state = silent.1
    let later = tick(state, at: 4060, failing: ["s"])

    #expect(silent.0 == nil, "a pause of all silences it")
    #expect(later.0 != nil, "nothing was lost by the silence")
  }

  @Test func test_atTheHourlyLimit_itWaits() {
    var state = tick(WakeState(), at: 0, failing: ["s"]).1
    state.notificationTimes = (0..<WakeLimits.notificationsPerHour).map {
      start.addingTimeInterval(3600 - Double($0))
    }

    let held = tick(state, at: 3600, failing: ["s"])

    #expect(held.0 == nil, "the limit counts every notice")
    #expect(held.1.failures["s"]?.told == false, "so it is still due")
  }

  @Test func test_twoSourcesFailing_areOneNotice() {
    var state = tick(WakeState(), at: 0, failing: ["a", "b"]).1
    let due = tick(state, at: 3600, failing: ["a", "b"])
    state = due.1

    #expect(due.0 != nil, "one notice")
    #expect(state.failures.values.allSatisfy { $0.told }, "both are told by it")
    #expect(state.notificationTimes.count == 1, "one place in the hourly limit")
  }

  @Test func test_aStartInTheFuture_isBroughtBackToNow() {
    var state = WakeState()
    state.failures["s"] = SourceFailure(since: start.addingTimeInterval(1_000_000))

    let next = tick(state, at: 0, failing: ["s"]).1

    #expect(next.failures["s"]?.since == start, "a clock that went back does not hide a failure")
  }
}

struct PauseNoticeTests {
  private func tick(
    _ state: WakeState, at seconds: TimeInterval, paused: Bool
  ) -> (WakeNotice?, WakeState) {
    WakePlanner.plan(
      rows: [], state: state, now: start.addingTimeInterval(seconds), detail: .names,
      wording: wording, failuresSilenced: paused, pausedAll: paused)
  }

  @Test func test_aWeekOfPausingEverything_isTold_thenAgainEachWeek() {
    let week = WakeLimits.pauseNotice
    var state = tick(WakeState(), at: 0, paused: true).1
    let early = tick(state, at: week - 1, paused: true)
    let due = tick(early.1, at: week, paused: true)
    let next = tick(due.1, at: week + 60, paused: true)
    let again = tick(next.1, at: 2 * week, paused: true)
    state = again.1

    #expect(early.0 == nil, "not yet a week")
    #expect(due.0?.title == "Mail notifications are paused", "the fixed text")
    #expect(due.0?.body.contains("mail-wake status") == true, "it points to the status")
    #expect(next.0 == nil, "once a week and not more often")
    #expect(again.0 != nil, "the next week")
    #expect(
      state.notificationTimes.count == 1, "the notice of the last hour counts toward the limit")
  }

  @Test func test_resumingForgetsTheWeek() {
    var state = tick(WakeState(), at: 0, paused: true).1
    state = tick(state, at: 1000, paused: false).1
    let back = tick(state, at: WakeLimits.pauseNotice + 2000, paused: true)

    #expect(state.pausedAllSince == nil, "an unpaused tick clears it")
    #expect(back.0 == nil, "a new pause starts its own week")
  }

  @Test func test_aTimeInTheFuture_isBroughtBackToNow() {
    var state = WakeState()
    state.pausedAllSince = start.addingTimeInterval(1e9)

    let next = tick(state, at: 0, paused: true).1

    #expect(next.pausedAllSince == start, "a clock that went back does not delay the notice")
  }
}
