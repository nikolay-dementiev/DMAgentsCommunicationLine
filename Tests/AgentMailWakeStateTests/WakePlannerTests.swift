import AgentMailWakeState
import Foundation
import Testing

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func row(
  _ key: String, name: String? = nil, pending: Int = 1, delivery: Delivery = .nothing,
  paused: Bool = false
) -> AgentRow {
  AgentRow(
    key: key, name: name ?? key, family: "fam", client: nil, folder: nil, sessionOpen: false,
    busySince: nil,
    observation: AgentObservation(
      pending: ["commline": pending], delivery: delivery, paused: paused))
}

private func plan(
  _ rows: [AgentRow], _ state: WakeState, at seconds: TimeInterval,
  detail: NotificationDetail = .names
) -> (WakeNotice?, WakeState) {
  WakePlanner.plan(
    rows: rows, state: state, now: start.addingTimeInterval(seconds), detail: detail,
    wording: Wording(timeZone: TimeZone(identifier: "UTC") ?? .current))
}

struct WakePlannerTests {
  @Test func test_aNoticeThatIsNotShown_keepsTheCountOfTheHeldBack() {
    var before = plan([row("a")], WakeState(), at: 0).1
    before.heldBack = 3
    let (notice, planned) = plan([row("a")], before, at: 120)
    guard let notice else {
      Issue.record("nothing was due")
      return
    }

    let kept = WakePlanner.unshown(planned, before: before, notice: notice)

    #expect(kept.heldBack == 3, "the next attempt says it again")
  }

  @Test func test_oneAgentThatIsRipe_isToldInOneNotification() {
    var state = WakeState()
    state = plan([row("a")], state, at: 0).1
    let (notice, next) = plan([row("a")], state, at: 120)

    #expect(notice?.keys == ["a"], "the agent that is ripe")
    #expect(notice?.title == "a has 1 unhandled mail", "the title names the agent")
    #expect(next.notificationTimes.count == 1, "the notification is counted")
  }

  @Test func test_agentsThatRipenInTheSameTick_areMergedIntoOneNotification() {
    var state = WakeState()
    let rows = ["a", "b", "c", "d", "e"].map { row($0) }
    state = plan(rows, state, at: 0).1
    let (notice, next) = plan(rows, state, at: 120)

    #expect(notice?.keys.sorted() == ["a", "b", "c", "d", "e"], "all five are in it")
    #expect(next.notificationTimes.count == 1, "one notification, however many agents")
    #expect(notice?.title == "Mail waits for 5 agents", "the title counts them")
    #expect(notice?.body.contains("and 2 more") == true, "three names, then the rest")
  }

  @Test func test_atTheHourlyCap_nobodyIsMarkedToldAndTheNextTickWithRoomMergesThem() {
    var state = WakeState()
    state.notificationTimes = (0..<WakeLimits.notificationsPerHour).map {
      start.addingTimeInterval(-3450 - Double($0))
    }
    state = plan([row("a")], state, at: 0).1
    let (held, afterCap) = plan([row("a")], state, at: 120)

    #expect(held == nil, "the cap is full")
    #expect(afterCap.agents["a"]?.told == nil, "not marked told: the mail is not lost")
    #expect(afterCap.heldBack == 1, "the held agent is counted")

    let (later, _) = plan([row("a")], afterCap, at: 180)
    #expect(later?.keys == ["a"], "the oldest notices have left the hour: the room is back")
    #expect(later?.body.contains("held back") == true, "the text says it was delayed")
  }

  @Test func test_aTimeInTheFutureInTheCapList_isDropped() {
    var state = WakeState()
    state.notificationTimes = Array(repeating: start.addingTimeInterval(7200), count: 10)
    state = plan([row("a")], state, at: 0).1

    #expect(
      plan([row("a")], state, at: 120).0 != nil, "a clock that went back cannot mute the notifier")
  }

  @Test func test_anAgentThatIsGone_isForgotten() {
    var state = WakeState()
    state = plan([row("a"), row("b")], state, at: 0).1

    state = plan([row("a")], state, at: 60).1

    #expect(state.agents.keys.sorted() == ["a"], "the state holds only agents seen this tick")
  }

  @Test func test_aGapOfTheSleepLength_restartsTheGraceOfAnAgentNotYetTold() {
    var state = WakeState()
    state = plan([row("a")], state, at: 0).1

    let (woke, next) = plan([row("a")], state, at: WakeLimits.sleepGap + 500)

    #expect(woke == nil, "the lid was closed: no notice at the first tick back")
    #expect(
      plan([row("a")], next, at: WakeLimits.sleepGap + 500 + 120).0 != nil, "told a grace later")
  }

  @Test func test_aSlowTimer_isNotASleep() {
    var state = WakeState()
    state = plan([row("a")], state, at: 0).1

    #expect(plan([row("a")], state, at: 200).0 != nil, "a 200 second gap is under the sleep gap")
  }

  @Test func test_minimalDetail_namesNobody() {
    var state = WakeState()
    state = plan([row("secret-name")], state, at: 0, detail: .minimal).1
    let (notice, _) = plan([row("secret-name")], state, at: 120, detail: .minimal)

    #expect(notice?.title == "Mail waiting for 1 agent", "a fixed title")
    #expect(notice?.body == "1 agent has unhandled mail", "a count only")
    #expect(
      notice?.title.contains("secret") == false && notice?.body.contains("secret") == false,
      "no name")
  }

  @Test func test_aReminder_isLabelledAsOne() {
    var state = WakeState()
    state = plan([row("a")], state, at: 0).1
    state = plan([row("a")], state, at: 120).1
    let (reminder, _) = plan([row("a")], state, at: 120 + 1800)

    #expect(reminder?.title == "Still waiting: a (1 mail)", "a reminder says so")
  }
}
