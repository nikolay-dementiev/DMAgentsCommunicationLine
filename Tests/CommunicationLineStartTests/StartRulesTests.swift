import CommunicationLineDomain
import CommunicationLineStart
import Foundation
import Testing

/// Who is asked, in what order, and what is said about everybody else. No clock, file or service.
struct StartRulesTests {
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)
  private let alpha = PrincipalID("alpha")
  private let beta = PrincipalID("beta")

  private static func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }

  private func pending(
    _ agent: PrincipalID, waited: TimeInterval = 90, count: Int = 1, kinds: [String] = ["wake"]
  ) -> PendingAgent {
    PendingAgent(agent: agent, kinds: kinds, count: count, oldestAt: Self.ago(waited))
  }

  private func quiet(_ seconds: TimeInterval = 600, session: String = "s") -> Readiness {
    .ready(sessionID: session, quietSince: Self.ago(seconds))
  }

  private func plan(
    pending: [PendingAgent] = [], starts: [PastStartSummary] = [],
    readiness: [PrincipalID: Readiness]? = nil, refusals: [PrincipalID: Refusal] = [:],
    stopped: Bool = false
  ) -> StartPlan {
    StartRules.plan(
      StartInput(
        now: Self.now, stopped: stopped, kind: .wake, pending: pending, starts: starts,
        readiness: readiness ?? [alpha: quiet(), beta: quiet()], refusals: refusals))
  }

  private func start(
    _ id: Int64 = 1, reserved: TimeInterval, posted: TimeInterval? = nil,
    active: TimeInterval? = nil, ended: TimeInterval? = nil, outcome: String? = nil,
    left: Int? = nil, leftOldestAt: Date? = nil
  ) -> PastStartSummary {
    PastStartSummary(
      id: id, agent: alpha, reservedAt: Self.ago(reserved), postedAt: posted.map(Self.ago),
      activityAt: active.map(Self.ago), endedAt: ended.map(Self.ago), outcome: outcome, left: left,
      // A start with mail left says since when; without saying otherwise, since it was reserved.
      leftOldestAt: leftOldestAt ?? ((left ?? 0) > 0 ? Self.ago(reserved) : nil))
  }

  private func refusal(
    _ reason: String, retryIn: TimeInterval? = nil, before: TimeInterval = 10, count: Int = 1
  ) -> Refusal {
    Refusal(
      reason: reason, retryAt: retryIn.map { Self.now.addingTimeInterval($0) },
      at: Self.ago(before), sessionID: "s", count: count, oldestAt: Self.ago(90))
  }

  // MARK: - Who is asked

  @Test func test_aQuietSessionWithAnOldEnoughLetter_isAsked() {
    let result = plan(pending: [pending(alpha)])

    #expect(result.ask == [alpha], "asked")
    #expect(result.states[alpha] == AgentStatus(.ready), "and said to be ready")
  }

  @Test(arguments: [(119.0, 90.0), (600.0, 59.0)])
  func test_aTurnJustOver_orALetterJustArrived_isNotAskedYet(quietFor: Double, waited: Double) {
    let result = plan(
      pending: [pending(alpha, waited: waited)], readiness: [alpha: quiet(quietFor)])

    #expect(result.ask.isEmpty, "not yet")
    #expect(result.states[alpha] == AgentStatus(.ready), "it will be asked by itself")
    #expect(result.lookAt <= Self.now.addingTimeInterval(1), "looks again when the time is up")
  }

  @Test func test_theLongestWaitingGoesFirst() {
    let result = plan(pending: [pending(alpha, waited: 70), pending(beta, waited: 200)])

    #expect(result.ask == [beta, alpha], "the order of waiting, not of the list")
  }

  @Test func test_lettersOfAnotherKind_areNotThisStartersBusiness() {
    let result = plan(pending: [pending(alpha, kinds: ["other"])])

    #expect(result.ask.isEmpty && result.states[alpha] == nil, "left alone")
  }

  @Test func test_stopped_asksNobody_andEveryoneIsOff() {
    let result = plan(
      pending: [pending(alpha)], starts: [start(reserved: 4000, left: 1)], stopped: true)

    #expect(result.ask.isEmpty, "nobody")
    #expect(result.states[alpha] == AgentStatus(.off, "stopped"), "and why")
  }

  @Test func test_whatTheStarterSays_isWhatIsShown() {
    let result = plan(
      pending: [pending(alpha), pending(beta)],
      readiness: [alpha: .notReady(reason: "session_closed"), beta: .noAnswer])

    #expect(result.ask.isEmpty, "nobody can be woken")
    #expect(result.states[alpha] == AgentStatus(.held, "session_closed"), "its reason")
    #expect(result.states[beta] == AgentStatus(.unknown), "no answer")
  }

  @Test func test_anAgentTheStarterWasNotAskedAbout_isUnknown() {
    let result = plan(pending: [pending(alpha)], readiness: [:])

    #expect(result.states[alpha] == AgentStatus(.unknown), "nothing is assumed")
  }

  // MARK: - An open start

  @Test func test_anOpenStart_isNeverAskedAgain() {
    let result = plan(
      pending: [pending(alpha)], starts: [start(reserved: 30, posted: 30, left: 1)])

    #expect(result.ask.isEmpty, "one at a time")
    #expect(result.states[alpha] == AgentStatus(.ready), "being handled")
  }

  @Test func test_postedAndNothingHappens_isHeld() {
    let result = plan(starts: [start(reserved: 61, posted: 61, left: 1)])

    #expect(result.states[alpha] == AgentStatus(.held, "no_activity"), "the line woke nobody")
  }

  @Test func test_openForHalfAnHour_isUnresolved() {
    let result = plan(starts: [start(reserved: 1800, posted: 1800, active: 1790, left: 1)])

    #expect(result.states[alpha] == AgentStatus(.held, "unresolved"), "not said to be working")
  }

  @Test func test_workingLongerThanFiveMinutesWithMailLeft_isLate() {
    let waiting = plan(starts: [start(reserved: 301, posted: 301, active: 300, left: 1)])
    let read = plan(starts: [start(reserved: 301, posted: 301, active: 300, left: 0)])

    #expect(waiting.states[alpha] == AgentStatus(.held, "late"), "the person is told")
    #expect(read.states[alpha] == AgentStatus(.ready), "nothing waits")
  }

  // MARK: - After a start

  @Test func test_endedWithMailLeft_isNotHandled_untilANewLetter() {
    let ended = start(reserved: 900, posted: 900, active: 890, ended: 800, left: 1)

    let before = plan(starts: [ended])
    let after = plan(pending: [pending(alpha)], starts: [ended])

    #expect(before.states[alpha] == AgentStatus(.held, "not_handled"), "shown")
    #expect(before.ask.isEmpty, "and not asked for the same mail")
    #expect(after.ask == [alpha], "a new letter lifts it")
  }

  @Test func test_notPosted_holdsUntilTheSessionWasQuietAgainSinceThen() {
    let failed = start(reserved: 300, ended: 300, outcome: "not_posted")

    let same = plan(
      pending: [pending(alpha)], starts: [failed], readiness: [alpha: quiet(600)])
    let turned = plan(
      pending: [pending(alpha)], starts: [failed],
      readiness: [alpha: quiet(200, session: "other")])

    #expect(same.states[alpha] == AgentStatus(.held, "not_posted"), "nothing has changed")
    #expect(same.ask.isEmpty, "not tried again")
    #expect(turned.ask == [alpha], "a turn since, or another session")
  }

  @Test func test_readyHasAnEnd_fromTheLaterOfLetterAndTurn() {
    let lettersOld = plan(
      pending: [pending(alpha, waited: 900)], readiness: [alpha: quiet(100)])
    let bothOld = plan(
      pending: [pending(alpha, waited: 900)], readiness: [alpha: quiet(301)])

    #expect(lettersOld.states[alpha] == AgentStatus(.ready), "its turn has just ended")
    #expect(bothOld.states[alpha] == AgentStatus(.held, "late"), "five minutes are over")
    #expect(bothOld.ask == [alpha], "and it is still asked for")
  }

  @Test func test_anOlderLetterAStartLeft_countsForTheEnd_whenANewOneArrives() {
    let ended = start(reserved: 900, posted: 900, active: 890, ended: 800, left: 1)

    let result = plan(pending: [pending(alpha, waited: 70)], starts: [ended])

    #expect(result.states[alpha] == AgentStatus(.held, "late"), "mail waits since that start")
    #expect(result.ask == [alpha], "and the new letter is asked for")
  }

  @Test func test_aNewLetterDuringALongStart_isNotCoveredByItForEver() {
    let working = start(reserved: 900, posted: 900, active: 890, left: 0)

    let soon = plan(pending: [pending(alpha, waited: 300)], starts: [working])
    let long = plan(pending: [pending(alpha, waited: 301)], starts: [working])

    #expect(soon.states[alpha] == AgentStatus(.ready), "the turn may still read it")
    #expect(long.states[alpha] == AgentStatus(.held, "late"), "the person is told")
  }

  @Test func test_aStartPostedForMailThatHasWaitedPastFiveMinutes_isStillLate() {
    let fresh = start(reserved: 30, posted: 30, active: 20, left: 1)

    let result = plan(pending: [pending(alpha, waited: 301)], starts: [fresh])

    #expect(result.states[alpha] == AgentStatus(.held, "late"), "the person is told all the same")
  }

  @Test func test_mailAnOpenStartSaw_countsItsFiveMinutesFromItsArrival() {
    let working = start(
      reserved: 30, posted: 30, active: 20, left: 1,
      leftOldestAt: Self.ago(301))

    let result = plan(starts: [working])

    #expect(result.states[alpha] == AgentStatus(.held, "late"), "it has waited five minutes")
  }

  // MARK: - Refusals

  @Test func test_aRefusalWithATime_isNotAskedBefore() {
    let early = plan(
      pending: [pending(alpha, count: 3)],
      refusals: [alpha: refusal("agent_limit", retryIn: 60, before: 900)])
    let due = plan(
      pending: [pending(alpha)], refusals: [alpha: refusal("agent_limit", retryIn: 0)])

    #expect(early.ask.isEmpty, "whatever else changed")
    #expect(early.states[alpha] == AgentStatus(.held, "limit"), "a limit")
    #expect(early.refusals[alpha] != nil, "still remembered")
    #expect(due.ask == [alpha], "when the time has come")
  }

  @Test func test_anotherRefusal_isAskedAgainOnAChange_orAfterFiveMinutes() {
    let same = plan(pending: [pending(alpha)], refusals: [alpha: refusal("listening")])
    let more = plan(
      pending: [pending(alpha, count: 2)], refusals: [alpha: refusal("listening")])
    let session = plan(
      pending: [pending(alpha)], readiness: [alpha: quiet(session: "t")],
      refusals: [alpha: refusal("listening")])
    let later = plan(
      pending: [pending(alpha)], refusals: [alpha: refusal("listening", before: 300)])

    #expect(same.ask.isEmpty && same.states[alpha] == AgentStatus(.held, "listening"), "waits")
    #expect(more.ask == [alpha], "another letter")
    #expect(session.ask == [alpha], "another session")
    #expect(later.ask == [alpha], "five minutes")
  }

  @Test(arguments: ["pair_limit", "agent_limit", "global_limit", "budget"])
  func test_everyLimit_isShownAsOne(reason: String) {
    #expect(StartRules.status(after: refusal(reason)) == AgentStatus(.held, "limit"), "\(reason)")
  }

  @Test func test_theRefusalsThatAreNotAHold() {
    #expect(StartRules.status(after: refusal("stopped")) == AgentStatus(.off, "stopped"), "off")
    #expect(StartRules.status(after: refusal("nothing_waits")) == nil, "nothing to say")
    #expect(
      StartRules.status(after: refusal("something_new"))
        == AgentStatus(.held, "something_new"), "an unknown reason holds")
  }
}
