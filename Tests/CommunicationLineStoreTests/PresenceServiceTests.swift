import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

private let ownUser: UInt32 = 501

private final class FakeProcesses: ProcessInspecting, @unchecked Sendable {
  var running: [Int32: RunningProcess] = [:]

  func process(of id: Int32) throws -> RunningProcess? { running[id] }
}

/// A report is stored for the principal of the token, with the start time the system gives, and a
/// session counts as open only while that very process runs.
struct PresenceServiceTests {
  private let fixture: MessagingFixture
  private let processes = FakeProcesses()
  private let presences: SQLitePresenceStore
  private let service: PresenceService

  init() throws {
    fixture = try MessagingFixture()
    presences = SQLitePresenceStore(store: fixture.identity.store)
    service = PresenceService(
      store: presences, authenticator: fixture.identity.service, processes: processes,
      userID: ownUser, clock: fixture.clock,
      observer: StartEndingService(
        ledger: SQLiteStartLedger(store: fixture.identity.store), processes: processes,
        authenticator: fixture.identity.service, clock: fixture.clock),
      transactions: SQLiteTransactionRunner(store: fixture.identity.store))
    processes.running[100] = RunningProcess(startMilliseconds: 5000, userID: ownUser)
    processes.running[200] = RunningProcess(startMilliseconds: 6000, userID: 0)
  }

  private func report(
    token: CredentialToken? = nil, client: String = "some-client", session: String = "s1",
    state: SessionState = .open, processID: Int64? = 100
  ) throws {
    try service.report(
      SessionReport(
        client: client, coverage: .turnEnd, sessionID: session, state: state,
        turn: .busy, processID: processID),
      token: token ?? fixture.alphaToken)
  }

  @Test func test_report_storesTheStartTimeAndTheServiceClock() throws {
    try report()

    #expect(
      try presences.presences() == [
        fixture.alpha.id: Presence(
          client: "some-client", coverage: .turnEnd, sessionID: "s1",
          state: .open, turn: .busy,
          process: ClientProcess(id: 100, startMilliseconds: 5000), reportedAt: fixture.clock.now())
      ])
  }

  @Test func test_anEndedSession_needsNoProcess() throws {
    try report(state: .ended, processID: nil)

    #expect(try presences.presence(of: fixture.alpha.id)?.process == nil)
  }

  private func stored() throws -> [String] {
    try presences.presences().values.map { "\($0.sessionID) \($0.state.rawValue)" }
  }

  @Test func test_aLateEndOfAnEarlierSession_leavesTheOpenOne() throws {
    try report(session: "a")

    try report(session: "b", state: .ended, processID: nil)

    #expect(try stored() == ["a open"], "the session that replaced it stays")
  }

  @Test func test_theEndOfTheOpenSession_isStored() throws {
    try report(session: "a")

    try report(session: "a", state: .ended, processID: nil)

    #expect(try stored() == ["a ended"], "its own end")
  }

  @Test func test_aNewSession_replacesTheOpenOne() throws {
    try report(session: "a")

    try report(session: "b")

    #expect(try stored() == ["b open"], "the newest session")
  }

  @Test(arguments: [
    ("no process runs with that id", SessionState.open, Int64(300)),
    ("another user's process", .open, 200),
    ("another user's process, although ended", .ended, 200),
    ("beyond any process id", .open, 1 << 40),
  ])
  func test_report_refusesAProcessThatIsNotOursAndRunning(
    _ name: String, state: SessionState, processID: Int64
  ) throws {
    #expect(throws: PresenceError.self, "\(name)") {
      try report(state: state, processID: processID)
    }
    #expect(try presences.presences().isEmpty, "\(name): nothing stored")
  }

  @Test func test_report_refusesAnOpenSessionWithoutAProcess() throws {
    #expect(throws: PresenceError.self) { try report(processID: nil) }
  }

  @Test(arguments: [
    ("", "s"), (String(repeating: "a", count: 41), "s"), ("Has Space", "s"), ("é", "s"),
    ("c", ""), ("c", String(repeating: "é", count: 101)), ("c", "line\nbreak"), ("c", "\u{7F}"),
    ("c", "right\u{202E}left"), ("c", "line\u{2028}separator"), ("c", "end\u{2029}"),
  ])
  func test_report_refusesANameOutsideItsLimits(_ client: String, _ session: String) throws {
    #expect(throws: PresenceError.self, "\(client.debugDescription) \(session.debugDescription)") {
      try report(client: client, session: session)
    }
  }

  @Test func test_report_acceptsTheLongestNames() throws {
    try report(
      client: String(repeating: "a-1", count: 13) + "z",
      session: String(repeating: "é", count: 100))

    #expect(try presences.presences().count == 1)
  }

  @Test func test_report_isForPrincipalsOnly() throws {
    #expect(throws: IdentityError.principalCredentialRequired) {
      try report(token: fixture.owner)
    }
  }

  @Test(arguments: [
    ("the same process", Optional(RunningProcess(startMilliseconds: 5000, userID: ownUser)), true),
    ("no process", nil, false),
    ("the id used again", RunningProcess(startMilliseconds: 5001, userID: ownUser), false),
  ])
  func test_aSession_isOpenOnlyWhileItsProcessRuns(
    _ name: String, now: RunningProcess?, open: Bool
  ) throws {
    try report()
    processes.running[100] = now

    let all = try service.current()

    #expect(all[fixture.alpha.id]?.state == (open ? .open : .ended), "\(name)")
    #expect(try presences.presence(of: fixture.alpha.id)?.state == .open, "\(name): no write")
  }
}

extension PresenceServiceTests {
  @Test func test_theEndOfATurn_isTheFirstIdleAfterBusy_ofTheSameSession() throws {
    func turn(_ turn: TurnState, session: String = "s1") throws -> Date? {
      try service.report(
        SessionReport(
          client: "some-client", coverage: .turnEnd, sessionID: session, state: .open,
          turn: turn, processID: 100),
        token: fixture.alphaToken)
      return try presences.presence(of: fixture.alpha.id)?.turnEndedAt
    }

    #expect(try turn(.idle) == nil, "idle without a turn before it ends nothing")
    #expect(try turn(.busy) == nil, "a turn under way has not ended")
    let ended = fixture.clock.now()
    #expect(try turn(.idle) == ended, "idle follows busy")
    fixture.clock.instant += 10
    #expect(try turn(.idle) == ended, "a repeated idle moves nothing")
    #expect(try turn(.busy) == ended, "the last end is known while the next turn runs")
    #expect(try turn(.idle, session: "s2") == nil, "another session starts unknown")
  }
}
