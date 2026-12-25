import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// How a start ends: by the reports of its session and by what the starter says.
struct StartEndingTests {
  private let world: StartWorld
  private var fixture: MessagingFixture { world.fixture }
  private let endings: StartEndingService
  private let presence: PresenceService
  private let start: Int64

  init() throws {
    world = try StartWorld()
    endings = StartEndingService(
      ledger: SQLiteStartLedger(store: world.fixture.identity.store),
      processes: world.fixture.processes, authenticator: world.fixture.identity.service,
      clock: world.fixture.clock)
    presence = PresenceService(
      store: world.presences, authenticator: world.fixture.identity.service,
      processes: world.fixture.processes, userID: UInt32(geteuid()), clock: world.fixture.clock,
      observer: endings,
      transactions: SQLiteTransactionRunner(store: world.fixture.identity.store))
    try world.rule(world.fixture.alpha, by: world.fixture.alphaPeer)
    try world.idle(world.fixture.alpha)
    try world.fixture.mail(from: world.fixture.alphaPeerToken, to: world.fixture.alpha)
    start = try admitted(try world.reserve(world.fixture.alpha)).start
  }

  private func report(
    _ turn: TurnState, session: String = "s", state: SessionState = .open, pid: Int64 = 100
  ) throws {
    try presence.report(
      SessionReport(
        client: "c", coverage: .turnEnd, sessionID: session, state: state, turn: turn,
        processID: state == .ended ? nil : pid),
      token: fixture.alphaToken)
  }

  private func row() throws -> String {
    try world.text(
      """
      SELECT coalesce(outcome, 'open') || ' posted:' || (posted_at_ms IS NOT NULL) ||
        ' active:' || (activity_at_ms IS NOT NULL) || ' used:' || coalesce(used_cents, '-')
      FROM starts
      """)
  }

  private func say(_ result: StartResult, about id: Int64? = nil) throws {
    try endings.report(start: id ?? start, result: result, starterToken: world.starter)
  }

  @Test func test_theTurnAfterTheReservation_endsTheStart() throws {
    try report(.busy)
    #expect(try row() == "open posted:0 active:1 used:-", "the turn began")

    try report(.idle)

    #expect(try row() == "turn_ended posted:0 active:1 used:-", "and ended")
  }

  @Test func test_anIdleWithoutATurn_endsNothing() throws {
    try report(.idle)

    #expect(try row() == "open posted:0 active:0 used:-", "no turn began yet")
  }

  @Test func test_theEndOfTheSession_endsTheStart() throws {
    try report(.idle, state: .ended)

    #expect(try row() == "session_ended posted:0 active:0 used:-")
  }

  @Test func test_anotherSessionOfAnotherProcess_neverEndsIt() throws {
    fixture.processes.run(101, startedAt: 5000)

    try report(.busy, session: "other", pid: 101)
    try report(.idle, session: "other", pid: 101)
    try report(.idle, session: "other", state: .ended)

    #expect(try row() == "open posted:0 active:0 used:-", "two sessions of one agent may live")
  }

  @Test func test_anotherSessionOfTheSameProcess_replacesTheOneThatWasStarted() throws {
    try report(.idle, session: "next")

    #expect(try row() == "session_ended posted:0 active:0 used:-", "a process holds one session")
  }

  @Test func test_aLateEndOfAReplacedSession_stillEndsItsStart() throws {
    fixture.processes.run(101, startedAt: 5000)
    try report(.idle, session: "next", pid: 101)

    try report(.idle, state: .ended)

    #expect(try row().hasPrefix("session_ended"), "the report is not stored, and still ends")
    #expect(try world.presences.presence(of: fixture.alpha.id)?.sessionID == "next", "not stored")
  }

  @Test func test_anyReportOfTheAgent_endsAStartWhoseClientIsGone() throws {
    fixture.processes.run(100, startedAt: 1)
    fixture.processes.run(101, startedAt: 5000)

    try report(.idle, session: "next", pid: 101)

    #expect(try row().hasPrefix("process_gone"), "its client is not there any more")
  }

  @Test func test_postedIsNoted_andTheStartStaysOpen() throws {
    try say(.posted)
    try say(.posted)

    #expect(try row() == "open posted:1 active:0 used:-", "twice changes nothing")
    #expect(throws: StartReportError.alreadyPosted(start)) { try say(.notPosted) }
  }

  @Test func test_notPosted_costsNothingAndStillCounts() throws {
    try say(.notPosted)
    try say(.notPosted)

    #expect(try row() == "not_posted posted:0 active:0 used:0", "ended at no cost")
    try fixture.mail(from: fixture.alphaPeerToken, to: fixture.alpha)
    #expect(reason(try world.reserve(fixture.alpha)) == .agentLimit, "one cold start in 5 hours")
  }

  @Test func test_theFirstPosted_isTakenWhateverEndedTheStart() throws {
    try report(.idle, state: .ended)

    try say(.posted)
    try say(.posted)

    #expect(try row() == "session_ended posted:1 active:0 used:-", "noted, the outcome stays")
    #expect(throws: StartReportError.alreadyPosted(start)) { try say(.notPosted) }
  }

  @Test func test_theFirstNotPosted_replacesTheOutcomeOfAnEndedStart() throws {
    try report(.idle, state: .ended)
    fixture.clock.instant += 60

    try say(.notPosted)

    #expect(try row() == "not_posted posted:0 active:0 used:0", "it cost nothing")
    #expect(
      try world.text("SELECT CAST(ended_at_ms < reserved_at_ms + 1000 AS TEXT) FROM starts") == "1",
      "it ended when the session did")
    #expect(throws: StartReportError.ended(start)) { try say(.posted) }
  }

  @Test func test_anUnknownStart_isRefused() throws {
    #expect(throws: StartReportError.unknownStart(99)) { try say(.posted, about: 99) }
  }

  @Test func test_theLettersOfANotPostedStart_countAgain() throws {
    try world.set("limits.starts.cold.principal", 5)
    try world.set("limits.starts.root", 1)

    try say(.notPosted)

    let waiting = try SQLiteStartRuleStore(store: fixture.identity.store).waiting(
      after: nil, limit: 10, within: StartReach(depth: 3, root: 1))
    #expect(waiting.map(\.count) == [1], "nobody was woken for it")
    #expect(
      try admitted(try world.reserve(fixture.alpha)).letters == 1, "and its root is not charged")
  }

  @Test func test_anOpenStartRefusesFirst_whateverElseIsTrue() throws {
    let named = StartAnswer.refused(StartBlock(reason: .startOpen, openStart: start))

    #expect(try world.reserve(fixture.alpha) == named, "also with nothing new waiting")
    #expect(
      try world.reserve(fixture.alpha, session: "other") == named,
      "also for a session the agent did not report")
  }

  @Test func test_anOpenStartWithoutAWord_isNamedInTheRefusal() throws {
    try fixture.mail(from: fixture.alphaPeerToken, to: fixture.alpha)

    #expect(
      try world.reserve(fixture.alpha)
        == .refused(StartBlock(reason: .startOpen, openStart: start)),
      "a starter that lost the answer learns the id")

    try say(.posted)

    #expect(
      try world.reserve(fixture.alpha) == .refused(StartBlock(reason: .startOpen)),
      "a posted one is not for it to take back")
  }

  @Test func test_onlyTheStarterReports() throws {
    #expect(throws: IdentityError.starterCredentialRequired) {
      try endings.report(start: start, result: .notPosted, starterToken: fixture.owner)
    }
  }
}
