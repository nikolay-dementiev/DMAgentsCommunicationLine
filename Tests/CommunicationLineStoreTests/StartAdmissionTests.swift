import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// A real store, a starter and the admission of starts on top of it.
struct StartWorld {
  let fixture: MessagingFixture
  let starter: CredentialToken
  let admission: StartAdmissionService
  let presences: SQLitePresenceStore

  /// `lag` is how far the clock of the windows is behind the wall clock.
  init(lag: TimeInterval = 0) throws {
    fixture = try MessagingFixture()
    starter = try fixture.identity.service.issueStarterCredential(ownerToken: fixture.owner)
    presences = SQLitePresenceStore(store: fixture.identity.store)
    admission = StartAdmissionService(
      ledger: SQLiteStartLedger(store: fixture.identity.store), presence: presences,
      principals: SQLiteIdentityStore(store: fixture.identity.store),
      processes: fixture.processes, waits: fixture.waitQuota,
      authenticator: fixture.identity.service, settings: fixture.settings,
      clock: LaggingClock(wall: fixture.clock, lag: lag), wall: fixture.clock, stop: NeverStopped())
  }

  var now: Date { fixture.clock.now() }

  func rule(_ agent: Principal, by source: Principal) throws {
    _ = try SQLiteStartRuleStore(store: fixture.identity.store).add(
      agent: agent.id, source: .principal(source.id), kind: .wake, at: now)
  }

  /// Puts `agent` in an idle session `s` of a running client.
  func idle(
    _ agent: Principal, session: String = "s", pid: Int32 = 100, turn: TurnState = .idle,
    state: SessionState = .open, turnEndedAt: Date? = nil
  ) throws {
    fixture.processes.run(pid, startedAt: 5000)
    try presences.save(
      Presence(
        client: "c", coverage: .turnEnd, sessionID: session, state: state, turn: turn,
        process: ClientProcess(id: pid, startMilliseconds: 5000), reportedAt: now,
        turnEndedAt: turnEndedAt),
      of: agent.id)
  }

  func reserve(_ agent: Principal, session: String = "s") throws -> StartAnswer {
    try admission.reserve(agent: agent.id, kind: "wake", sessionID: session, starterToken: starter)
  }

  func set(_ key: String, _ value: Int) throws {
    _ = try fixture.settings.change(
      SettingAddress(key: key, scope: .global, subject: nil), to: .integer(Int64(value)),
      ownerToken: fixture.owner)
  }

  func endStarts() throws {
    try fixture.identity.raw().execute(
      "UPDATE starts SET ended_at_ms = 1, outcome = 'turn_ended' WHERE ended_at_ms IS NULL")
  }

  func text(_ query: String) throws -> String { try fixture.identity.raw().text(query) }
}

struct NeverStopped: StartStopReading {
  func isStopped() -> Bool { false }
}

struct LaggingClock: WallClock {
  let wall: any WallClock
  let lag: TimeInterval

  func now() -> Date { wall.now() - lag }
}

func admitted(_ answer: StartAnswer) throws -> StartReservation {
  guard case .admitted(let reservation) = answer else {
    try #require(Bool(false), "refused: \(answer)")
    throw StartRuleError.unknownRule(0)
  }
  return reservation
}

func reason(_ answer: StartAnswer) -> StartRefusal? {
  guard case .refused(let block) = answer else { return nil }
  return block.reason
}

/// Who may be started now.
struct StartAdmissionTests {
  private let world: StartWorld
  private var fixture: MessagingFixture { world.fixture }

  init() throws {
    world = try StartWorld()
    try world.rule(fixture.alpha, by: fixture.alphaPeer)
    try world.idle(fixture.alpha)
  }

  private func letter(from token: CredentialToken? = nil) throws {
    try fixture.mail(from: token ?? fixture.alphaPeerToken, to: fixture.alpha)
  }

  /// The mark of each start: how far down the mail of its agent it has seen.
  private func marks() throws -> String {
    try world.text(
      """
      SELECT coalesce(group_concat(id || ':' || coalesce(shown_through, '-'), ' '), '')
      FROM (SELECT id, shown_through FROM starts ORDER BY id)
      """)
  }

  private func roots() throws -> String {
    try world.text(
      """
      SELECT coalesce(group_concat(start_id || ':' || root || '/' || charged, ' '), '')
      FROM (SELECT * FROM start_roots ORDER BY start_id, root)
      """)
  }

  @Test func test_aWaitingLetter_isAdmittedAndWrittenDown() throws {
    try letter()
    try letter()

    let start = try admitted(try world.reserve(fixture.alpha))

    #expect(
      start == StartReservation(start: start.start, letters: 2, warmth: .cold, reservedCents: 300),
      "no turn is known, so cold")
    #expect(try marks() == "1:2", "both letters are seen")
    #expect(try roots() == "1:1/1 1:2/1", "each is a root of its own, charged")
    #expect(try world.text("SELECT sender FROM start_senders") == fixture.alphaPeer.id.rawValue)
    #expect(
      try world.text(
        "SELECT agent || ' ' || warmth || ' ' || reserved_cents || ' ' || depth FROM starts")
        == "\(fixture.alpha.id.rawValue) cold 300 0", "the start row")
  }

  @Test func test_aTurnThatEndedRecently_makesTheStartWarm() throws {
    try letter()
    try world.idle(fixture.alpha, turnEndedAt: world.now - 100)

    let start = try admitted(try world.reserve(fixture.alpha))

    #expect(start.warmth == .warm, "within the window")
    #expect(start.reservedCents == 50, "the warm price")
  }

  @Test func test_withoutACountingLetter_nothingWaits() throws {
    #expect(reason(try world.reserve(fixture.alpha)) == .nothingWaits, "no letter")

    try letter(from: fixture.alphaHeadToken)

    #expect(reason(try world.reserve(fixture.alpha)) == .nothingWaits, "no rule covers the sender")
  }

  @Test func test_theSession_mustBeTheOneReportedAndRunning() throws {
    try letter()

    #expect(reason(try world.reserve(fixture.alpha, session: "t")) == .sessionUnknown, "other id")
    try world.idle(fixture.alpha, state: .ended)
    #expect(reason(try world.reserve(fixture.alpha)) == .sessionUnknown, "ended")
    try world.idle(fixture.alpha)
    fixture.processes.run(100, startedAt: 9000)
    #expect(reason(try world.reserve(fixture.alpha)) == .sessionUnknown, "another process")
  }

  @Test func test_aBusySession_orAParkedWait_isNotStarted() throws {
    try letter()
    try world.idle(fixture.alpha, turn: .busy)
    #expect(reason(try world.reserve(fixture.alpha)) == .sessionBusy, "in a turn")

    try world.idle(fixture.alpha)
    let place = try fixture.waitQuota.acquire(
      principal: fixture.alpha.id, at: world.now, global: 5, perPrincipalLimit: 5)
    #expect(reason(try world.reserve(fixture.alpha)) == .listening, "it waits already")
    fixture.waitQuota.release(principal: fixture.alpha.id, place: place)
    #expect(try admitted(try world.reserve(fixture.alpha)).letters == 1, "refusals noted nothing")
  }

  @Test func test_oneOpenStartPerAgent() throws {
    try letter()
    _ = try world.reserve(fixture.alpha)
    try letter()

    #expect(reason(try world.reserve(fixture.alpha)) == .startOpen, "the first has not ended")
    #expect(try fixture.count("starts") == 1, "nothing written")
  }

  @Test func test_anOpenStartOfAGoneClient_endsAndDoesNotBlock() throws {
    try world.set("limits.starts.cold.principal", 5)
    try letter()
    _ = try world.reserve(fixture.alpha)
    try letter()
    fixture.processes.run(100, startedAt: 1)
    try world.idle(fixture.alpha, pid: 101)

    let second = try admitted(try world.reserve(fixture.alpha))

    #expect(second.letters == 1, "only the new letter counts")
    #expect(
      try world.text("SELECT outcome FROM starts ORDER BY id LIMIT 1") == "process_gone",
      "the first one ended")
    #expect(try marks() == "1:1 2:2", "the letter that arrived during the first start counted")
  }

  @Test func test_aNotedLetter_neverCountsAgain() throws {
    try letter()
    _ = try world.reserve(fixture.alpha)
    try world.endStarts()

    #expect(
      reason(try world.reserve(fixture.alpha)) == .nothingWaits, "still pending, already used")
  }

  @Test func test_thePairLimit_stopsOneSenderAndSparesAnother() throws {
    try world.set("limits.starts.pair", 1)
    try world.set("limits.starts.cold.principal", 5)
    try letter()
    _ = try world.reserve(fixture.alpha)
    try world.endStarts()
    try letter()

    #expect(
      try world.reserve(fixture.alpha)
        == .refused(StartBlock(reason: .pairLimit, retryAt: world.now + StartQuota.pairWindow)),
      "one start by this sender in a day")

    try world.rule(fixture.alpha, by: fixture.alphaHead)
    try letter(from: fixture.alphaHeadToken)
    let second = try admitted(try world.reserve(fixture.alpha))

    #expect(second.letters == 1, "the letter of the other sender counts")
    #expect(try marks().hasSuffix("2:3"), "the blocked one is seen too")
  }

  @Test func test_aRootWithoutStartsLeft_givesNoReason() throws {
    try world.set("limits.starts.root", 1)
    try letter()
    let used = try fixture.identity.raw()
    try used.execute("INSERT INTO start_roots VALUES (99, 1, 1, 0)")

    #expect(reason(try world.reserve(fixture.alpha)) == .nothingWaits, "its own root is used up")
  }

  @Test func test_aLetterOfAStart_needsEveryRootToHaveStartsLeft() throws {
    try world.set("limits.starts.root", 1)
    let database = try fixture.identity.raw()
    try database.execute(
      """
      INSERT INTO starts (id, agent, kind, session_id, client_pid, client_pid_start_ms,
        reserved_at_ms, warmth, reserved_cents, depth)
      VALUES (50, '\(fixture.alphaPeer.id.rawValue)', 'wake', 'p', 100, 5000, 1, 'warm', 0, 0)
      """)
    try database.execute(
      "INSERT INTO start_roots VALUES (50, 500, 0, 0), (50, 600, 0, 0), (7, 600, 1, 0)")
    try letter()

    #expect(reason(try world.reserve(fixture.alpha)) == .nothingWaits, "one root of two is used up")
  }

  @Test func test_aLetterTooDeepOrOfUnknownDepth_givesNoReason() throws {
    try letter()
    let database = try fixture.identity.raw()
    try database.execute("DROP TRIGGER messages_are_immutable")

    try database.execute("UPDATE messages SET depth = 4")
    #expect(reason(try world.reserve(fixture.alpha)) == .nothingWaits, "deeper than 3")
    try database.execute("UPDATE messages SET depth = NULL")
    #expect(reason(try world.reserve(fixture.alpha)) == .nothingWaits, "stored before the depth")
    try database.execute("UPDATE messages SET depth = 3")
    #expect(try admitted(try world.reserve(fixture.alpha)).letters == 1, "3 is still allowed")
    #expect(try world.text("SELECT CAST(depth AS TEXT) FROM starts") == "3", "the start is as deep")
  }

  @Test func test_aLetterThatOnlyWaited_bringsNeitherDepthNorRoots() throws {
    try letter()
    try letter(from: fixture.alphaHeadToken)
    let database = try fixture.identity.raw()
    try database.execute("DROP TRIGGER messages_are_immutable")
    try database.execute("UPDATE messages SET depth = 9 WHERE seq = 2")

    _ = try world.reserve(fixture.alpha)

    #expect(try marks() == "1:2", "a letter without a rule is seen")
    #expect(try roots() == "1:1/1", "and brings no root")
    #expect(try world.text("SELECT CAST(depth AS TEXT) FROM starts") == "0", "and no depth")
  }

  @Test func test_theStartTakesTheGreatestDepthOfItsReasons() throws {
    try letter()
    try letter()
    let database = try fixture.identity.raw()
    try database.execute("DROP TRIGGER messages_are_immutable")
    try database.execute("UPDATE messages SET depth = 2 WHERE seq = 2")

    _ = try world.reserve(fixture.alpha)

    #expect(try world.text("SELECT CAST(depth AS TEXT) FROM starts") == "2", "the greatest")
  }

  @Test func test_theCountAndMoneyLimits_holdAcrossAgents() throws {
    try world.rule(fixture.alphaHead, by: fixture.alphaPeer)
    try world.idle(fixture.alphaHead, pid: 200)
    try letter()
    try fixture.mail(from: fixture.alphaPeerToken, to: fixture.alphaHead)
    _ = try world.reserve(fixture.alpha)

    try world.set("limits.starts.cold.global", 1)
    #expect(reason(try world.reserve(fixture.alphaHead)) == .globalLimit, "one cold start in all")
    try world.set("limits.starts.cold.global", 3)
    try world.set("limits.starts.budget.short", 599)
    #expect(reason(try world.reserve(fixture.alphaHead)) == .budget, "300 are reserved already")
    try world.set("limits.starts.budget.short", 600)
    #expect(try admitted(try world.reserve(fixture.alphaHead)).reservedCents == 300, "it fits")
    try world.endStarts()
    try letter()
    #expect(reason(try world.reserve(fixture.alpha)) == .agentLimit, "one cold start of an agent")
  }

  @Test(arguments: [
    ("limits.starts.warm.principal", StartRefusal.agentLimit, true),
    ("limits.starts.warm.global", .globalLimit, true),
    ("limits.starts.cold.principal", .agentLimit, false),
    ("limits.starts.cold.global", .globalLimit, false),
    ("limits.starts.pair", .pairLimit, false),
    ("limits.starts.root", .nothingWaits, false),
    ("limits.starts.budget.short", .budget, false),
    ("limits.starts.budget.week", .budget, false),
  ])
  func test_eachLimitAtZero_admitsNothing(key: String, expected: StartRefusal, warm: Bool) throws {
    try letter()
    if warm { try world.idle(fixture.alpha, turnEndedAt: world.now) }
    try world.set(key, 0)

    #expect(reason(try world.reserve(fixture.alpha)) == expected, "\(key)")
  }

  @Test func test_theDepthLimit_isTheOneOfItsSetting() throws {
    try world.set("limits.starts.depth", 0)
    try letter()
    let database = try fixture.identity.raw()
    try database.execute("DROP TRIGGER messages_are_immutable")
    try database.execute("UPDATE messages SET depth = 1")

    #expect(reason(try world.reserve(fixture.alpha)) == .nothingWaits, "one deeper than allowed")
  }

  /// A turn's end is written by the wall clock, so its age is measured by it too.
  @Test func test_warmth_isMeasuredByTheClockThatSawTheTurnEnd() throws {
    let lagging = try StartWorld(lag: 7200)
    try lagging.rule(lagging.fixture.alpha, by: lagging.fixture.alphaPeer)
    _ = try lagging.fixture.messages.send(
      token: lagging.fixture.alphaPeerToken, to: [lagging.fixture.alpha.id], subject: "s",
      body: "b")
    try lagging.idle(lagging.fixture.alpha, turnEndedAt: lagging.now)

    let reservation = try admitted(try lagging.reserve(lagging.fixture.alpha))

    #expect(reservation.warmth == .warm, "the turn has just ended")
  }

  @Test func test_retryAt_isAMomentOfTheWallClock() throws {
    let lagging = try StartWorld(lag: 7200)
    try lagging.rule(lagging.fixture.alpha, by: lagging.fixture.alphaPeer)
    let send = {
      _ = try lagging.fixture.messages.send(
        token: lagging.fixture.alphaPeerToken, to: [lagging.fixture.alpha.id], subject: "s",
        body: "b")
    }
    try send()
    try lagging.idle(lagging.fixture.alpha)
    _ = try admitted(try lagging.reserve(lagging.fixture.alpha))
    try lagging.endStarts()
    try send()

    let answer = try lagging.reserve(lagging.fixture.alpha)

    #expect(
      answer
        == .refused(StartBlock(reason: .agentLimit, retryAt: lagging.now + StartQuota.shortWindow)),
      "five hours from the wall clock's now")
  }

  @Test func test_onlyTheStarter_forAKnownAgentAndKind() throws {
    #expect(throws: IdentityError.starterCredentialRequired) {
      try world.admission.reserve(
        agent: fixture.alpha.id, kind: "wake", sessionID: "s", starterToken: fixture.owner)
    }
    #expect(throws: StartRuleError.unsupportedKind("spawn")) {
      try world.admission.reserve(
        agent: fixture.alpha.id, kind: "spawn", sessionID: "s", starterToken: world.starter)
    }
    #expect(throws: IdentityError.unknownPrincipal(PrincipalID("nobody"))) {
      try world.admission.reserve(
        agent: PrincipalID("nobody"), kind: "wake", sessionID: "s", starterToken: world.starter)
    }
  }
}
