import CommunicationLineDomain
import CommunicationLineStart
import Foundation
import Testing

/// The runner around one start, and what it does after being interrupted.
struct StartRunnerTests {
  private let world = RunnerWorld()

  @Test func test_oneStart_isNotedBeforeThePost_andReportedAfter() {
    world.waits(world.alpha)

    _ = world.runner().look()

    #expect(
      world.events
        == ["reserve alpha", "journal 1", "post 1 to s", "report 1 posted", "clear"],
      "this order and no other")
    #expect(world.states[world.alpha] == AgentStatus(.ready), "being handled")
  }

  @Test func test_twoAgents_areStartedOneAfterTheOther_longestFirst() {
    world.waits(world.alpha, waited: 70)
    world.waits(world.beta, waited: 300)

    _ = world.runner().look()

    #expect(
      world.events.filter { $0.hasPrefix("reserve") || $0 == "clear" }
        == ["reserve beta", "clear", "reserve alpha", "clear"], "never two at once")
  }

  @Test func test_anAgentTheServiceAnswersWithAnError_isHeld_andTheOthersAreStarted() {
    world.waits(world.alpha, waited: 300)
    world.waits(world.beta, waited: 70)
    world.reserveErrors[world.alpha] = .refused("bad_request")
    let runner = world.runner()

    for round in 1...3 {
      _ = runner.look()

      #expect(world.states[world.alpha] == AgentStatus(.held, "bad_request"), "round \(round)")
      #expect(world.known, "the others are still known in round \(round)")
      world.now.addTimeInterval(15)
    }

    #expect(world.events.contains("post 1 to s"), "beta is started in the first look")
    #expect(
      world.events.filter { $0 == "reserve alpha" }.count == 1,
      "not asked again while nothing changed: \(world.events)")
    #expect(world.notes.contains("reserve_refused"), "said in the log: \(world.notes)")
  }

  @Test(arguments: [StartServiceError.unreachable, .unreadable])
  func test_aServiceThatDoesNotAnswerTheReservation_endsTheLook(error: StartServiceError) {
    world.waits(world.alpha, waited: 300)
    world.waits(world.beta, waited: 70)
    world.reserveErrors[world.alpha] = error

    _ = world.runner().look()

    #expect(!world.events.contains("reserve beta"), "nobody else is asked for")
    #expect(!world.known, "nothing is known")
  }

  @Test func test_aStopSetWhileTheReservationWasMade_postsNothing() {
    world.waits(world.alpha)
    // The second question to the starter is the one just before the reservation.
    var asked = 0
    world.onReadiness = { [world] in
      asked += 1
      if asked == 2 { world.stopped = true }
    }

    _ = world.runner().look()

    #expect(
      world.events == ["reserve alpha", "journal 1", "report 1 not_posted", "clear"],
      "admitted before the stop, and not posted")
  }

  @Test func test_whileStopped_nothingIsReserved_andOpenStartsAreAskedToStopOnce() {
    world.stopped = true
    world.waits(world.alpha)
    world.open(4, world.beta, posted: true)
    let runner = world.runner()

    _ = runner.look()
    _ = runner.look()

    #expect(world.events == ["stop 4"], "once")
    #expect(world.states[world.alpha] == AgentStatus(.off, "stopped"), "off")
    #expect(world.notes.contains("cannot_stop"), "noted")
  }

  @Test func test_aSessionThatIsGoneByTheTimeOfTheStart_isNotReservedFor() {
    world.waits(world.alpha)
    world.onReadiness = { [world] in
      world.readiness[world.alpha] = .notReady(reason: "session_busy")
    }

    _ = world.runner().look()

    #expect(world.events.isEmpty, "asked once more just before")
  }

  @Test(arguments: [PostOutcome.posted, .notKnown])
  func test_anOutcomeThatIsNotKnown_countsAsPosted(outcome: PostOutcome) {
    world.waits(world.alpha)
    world.outcome = outcome

    _ = world.runner().look()

    #expect(world.events.contains("report 1 posted"), "never posted twice on a guess")
  }

  @Test func test_aLineThatCouldNotBePosted_isReportedSo_andHeld() {
    world.waits(world.alpha)
    world.outcome = .notPosted(reason: "no_socket")

    _ = world.runner().look()

    #expect(world.events.contains("report 1 not_posted"), "said")
    #expect(world.states[world.alpha] == AgentStatus(.held, "no_socket"), "shown with its reason")
  }

  @Test func test_theReasonOfALineThatWasNotPosted_staysOverTheNextLooks() {
    world.waits(world.alpha)
    world.outcome = .notPosted(reason: "other_process")
    let runner = world.runner()

    _ = runner.look()
    _ = runner.look()

    #expect(world.states[world.alpha] == AgentStatus(.held, "other_process"), "still why")
  }

  @Test func test_aNoteThatCannotBeWritten_meansNoPost() {
    world.waits(world.alpha)
    world.journalFails = true

    _ = world.runner().look()

    #expect(world.events == ["reserve alpha", "report 1 not_posted", "clear"], "not posted")
    #expect(world.notes.contains("journal_failed"), "noted")
  }

  @Test func test_aRefusal_isRemembered_andNotAskedAgainAtOnce() {
    world.waits(world.alpha)
    world.answers[world.alpha] = .refused(
      reason: "agent_limit", retryAt: world.now.addingTimeInterval(1000))
    let runner = world.runner()

    _ = runner.look()
    #expect(world.states[world.alpha] == AgentStatus(.held, "limit"), "after the answer")
    world.now += 600
    _ = runner.look()

    #expect(world.events == ["reserve alpha"], "asked once")
    #expect(world.states[world.alpha] == AgentStatus(.held, "limit"), "and still shown")
  }

  @Test func test_mailThatWaitedPastFiveMinutes_isLate_alsoWhenItsAgentIsStartedNow() {
    world.waits(world.alpha, waited: 301)

    _ = world.runner().look()

    #expect(world.events.contains("report 1 posted"), "started")
    #expect(world.states[world.alpha] == AgentStatus(.held, "late"), "and still not handled")
  }

  @Test func test_aStartForANewLetter_doesNotHideAnOlderOneAnEarlierStartLeft() {
    world.waits(world.alpha, waited: 70)
    world.starts.append(
      PastStartSummary(
        id: 3, agent: world.alpha, reservedAt: world.now.addingTimeInterval(-900),
        postedAt: world.now.addingTimeInterval(-900),
        activityAt: world.now.addingTimeInterval(-890),
        endedAt: world.now.addingTimeInterval(-800), outcome: "turn_ended", left: 1,
        leftOldestAt: world.now.addingTimeInterval(-960)))

    _ = world.runner().look()

    #expect(world.events.contains("report 1 posted"), "started for the new one")
    #expect(world.states[world.alpha] == AgentStatus(.held, "late"), "the older still waits")
  }

  // MARK: - Interrupted

  @Test func test_aStartInTheNote_mayHaveBeenPosted_andSoItIsReported() {
    world.waits(world.alpha)
    world.open(9, world.alpha)
    world.journalled = 9

    _ = world.runner().look()

    #expect(world.events == ["report 9 posted", "clear"], "and nothing is posted again")
  }

  @Test func test_anOpenStartWithoutAWordOrANote_wasNeverPosted() {
    world.open(9, world.alpha)

    _ = world.runner().look()

    #expect(world.events == ["report 9 not_posted", "clear"], "so it is closed")
  }

  @Test func test_aReportThatDoesNotArrive_isRepeated_beforeAnythingElse() {
    world.waits(world.alpha)
    world.waits(world.beta)
    world.outcome = .notPosted(reason: "no_socket")
    world.reportError = .unreachable
    let runner = world.runner()

    _ = runner.look()
    #expect(world.events == ["reserve alpha", "journal 1", "post 1 to s"], "nothing further")
    #expect(!world.known, "the service does not answer")
    world.events = []
    world.reportError = nil
    world.waiting = []
    _ = runner.look()

    #expect(
      world.events == ["report 1 not_posted", "clear"], "the word it had, not the note's guess")
  }

  @Test func test_aReportTheServiceRefuses_isNotRepeatedForEver() {
    world.journalled = 9
    world.reportError = .refused("unknown_start")

    _ = world.runner().look()

    #expect(world.journalled == nil, "cleared")
    #expect(world.notes.contains("report_refused"), "noted")
  }

  @Test func test_aServiceThatDoesNotAnswer_makesEveryoneUnknown() {
    world.waits(world.alpha)
    world.answers[world.alpha] = .refused(reason: "listening", retryAt: nil)
    let runner = world.runner()
    _ = runner.look()

    world.serviceError = .unreachable
    _ = runner.look()

    #expect(!world.known, "nothing is claimed")
    #expect(world.notes.contains("service_unreachable"), "noted")
  }

  @Test func test_aRunnerStartedAgainAtEveryLook_doesTheSame() {
    func record(fresh: Bool) -> [String] {
      let other = RunnerWorld()
      other.waits(other.alpha)
      other.waits(other.beta, waited: 70)
      other.answers[other.beta] = .refused(reason: "agent_limit", retryAt: nil)
      var runner = other.runner()
      var seen: [String] = []
      for _ in 0..<5 {
        if fresh { runner = other.runner() }
        _ = runner.look()
        seen.append(
          other.states.map { "\($0.key.rawValue) \($0.value)" }.sorted().joined(separator: "; "))
        other.waiting.removeAll { $0.agent == other.alpha }
        other.now += 30
      }
      return seen + other.events.filter { $0 != "reserve beta" }
    }

    #expect(record(fresh: true) == record(fresh: false), "nothing hangs on what it remembers")
  }

  @Test func test_runLooksUntilItIsToldToEnd() {
    var pauses: [TimeInterval] = []

    world.runner().run(until: { pauses.count == 3 }, pause: { pauses.append($0) })

    #expect(pauses == [15, 15, 15], "every fifteen seconds")
  }
}
