import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStart
import Darwin
import Foundation
import Testing

/// When an agent may be woken, and what is handed to the part that posts.
final class WakeStarterTests {
  private let store: URL
  private let poster = SpyPoster()
  private let log = SpyLog()
  private static let agent = PrincipalID("a-1")
  private static let since = Date(timeIntervalSince1970: 1_800_000_000)

  init() throws {
    store = URL(
      fileURLWithPath: "/tmp/clw-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: false)
  }

  deinit { try? FileManager.default.removeItem(at: store) }

  private var consent: ConsentStore { ConsentStore(storeFolder: store) }
  private var files: SessionFiles { SessionFiles(storeFolder: store) }

  private func starter(_ processes: [Int32: Int64] = [100: 7, 200: 8]) -> WakeStarter {
    WakeStarter(
      consents: consent, sessions: files, processes: Processes(processes), poster: poster, log: log)
  }

  @discardableResult
  private func switchOn(_ agent: PrincipalID = WakeStarterTests.agent) throws -> Int {
    try consent.add(agent, madeRules: []).number
  }

  private func record(
    _ session: String = "s-1", number: Int, pid: Int32 = 100, started: Int64 = 7,
    turn: TurnState = .idle, end: TurnEnd? = .finished, background: BackgroundWork = .none,
    permissions: PermissionChecks = .asked, inbox: String? = "/tmp/inbox-1"
  ) -> SessionRecord {
    SessionRecord(
      agent: Self.agent, consent: number, sessionID: session,
      process: ClientProcess(id: pid, startMilliseconds: started), turn: turn, end: end,
      since: Self.since, background: background, permissions: permissions, inbox: inbox)
  }

  private func sessions() throws -> [String] { try files.listing().records.map(\.sessionID) }

  @Test func test_aFinishedQuietSession_ofAnAgentSwitchedOn_isReady() throws {
    try files.write(record(number: try switchOn()))

    #expect(starter().readiness(of: Self.agent) == .ready(sessionID: "s-1", quietSince: Self.since))
  }

  /// A session that said nothing for days is still there as long as its process is.
  @Test func test_aSessionSilentForThreeDays_isStillReady() throws {
    try files.write(record(number: try switchOn()))
    let path = store.path + "/start/sessions"
    let past = Date().addingTimeInterval(-3 * 24 * 3600)
    for name in try FileManager.default.contentsOfDirectory(atPath: path) {
      try FileManager.default.setAttributes(
        [.modificationDate: past], ofItemAtPath: path + "/" + name)
    }

    #expect(starter().readiness(of: Self.agent) == .ready(sessionID: "s-1", quietSince: Self.since))
  }

  struct Case: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var turn: TurnState = .idle
    var end: TurnEnd? = .finished
    var background: BackgroundWork = .none
    var permissions: PermissionChecks = .asked
    var inbox: String? = "/tmp/inbox-1"
    let reason: String
  }

  @Test(arguments: [
    Case(testDescription: "busy", turn: .busy, end: nil, reason: "turn_open"),
    Case(testDescription: "interrupted", end: .interrupted, reason: "interrupted"),
    Case(testDescription: "failed", end: .failed, reason: "turn_failed"),
    Case(testDescription: "no turn", end: nil, reason: "no_turn_yet"),
    Case(testDescription: "work behind", background: .some, reason: "background_work"),
    Case(testDescription: "work unknown", background: .unknown, reason: "session_unclear"),
    Case(testDescription: "checks off", permissions: .skipped, reason: "permission_checks_off"),
    Case(testDescription: "checks unknown", permissions: .unknown, reason: "session_unclear"),
    Case(testDescription: "no address", inbox: nil, reason: "no_inbox"),
    Case(testDescription: "empty address", inbox: "", reason: "no_inbox"),
  ])
  func test_aSessionThatMayNotBeWoken_saysWhy(_ made: Case) throws {
    try files.write(
      record(
        number: try switchOn(), turn: made.turn, end: made.end, background: made.background,
        permissions: made.permissions, inbox: made.inbox))

    #expect(starter().readiness(of: Self.agent) == .notReady(reason: made.reason))
  }

  @Test func test_anAgentNobodySwitchedOn_isNotEnabled() throws {
    try files.write(record(number: 1))

    #expect(starter().readiness(of: Self.agent) == .notReady(reason: "not_enabled"))
  }

  @Test func test_noFile_isNoSession() throws {
    try switchOn()

    #expect(starter().readiness(of: Self.agent) == .notReady(reason: "no_session"))
  }

  @Test func test_twoLivingSessions_areTooMany() throws {
    let number = try switchOn()
    try files.write(record(number: number))
    try files.write(record("s-2", number: number, pid: 200, started: 8))

    #expect(starter().readiness(of: Self.agent) == .notReady(reason: "two_sessions"))
  }

  /// A process id is used again, so the start time belongs to the session.
  @Test(arguments: [[:], [Int32(100): Int64(999)]])
  func test_aSessionWhoseProcessIsGone_isNoSessionAndLosesItsFile(
    _ running: [Int32: Int64]
  ) throws {
    try files.write(record(number: try switchOn()))

    #expect(
      starter(running).readiness(of: Self.agent) == .notReady(reason: "no_session"),
      "a gone client has no session")
    #expect(try sessions().isEmpty, "removed")
  }

  @Test func test_aFileOfAnEarlierConsent_saysNothingAndIsRemoved() throws {
    let earlier = try switchOn()
    try files.write(record(number: earlier))
    try consent.switchOff(Self.agent)
    try switchOn()

    #expect(
      starter().readiness(of: Self.agent) == .notReady(reason: "no_session"),
      "an earlier consent's file is not read")
    #expect(try sessions().isEmpty, "removed")
  }

  @Test func test_aFileThatIsNoRecord_makesThisLookUnclear_andIsRemoved() throws {
    try files.write(record(number: try switchOn()))
    let bad = store.path + "/start/sessions/x.json"
    FileManager.default.createFile(atPath: bad, contents: Data("{".utf8))
    chmod(bad, 0o600)
    let starter = starter()

    #expect(starter.readiness(of: Self.agent) == .notReady(reason: "session_unclear"), "this look")
    #expect(!FileManager.default.fileExists(atPath: bad), "removed")
    #expect(
      starter.readiness(of: Self.agent) == .ready(sessionID: "s-1", quietSince: Self.since), "next")
  }

  @Test func test_aConsentFileThatCannotBeTrusted_isUnclearAndLogged() throws {
    try files.write(record(number: try switchOn()))
    chmod(store.path + "/start/consent.json", 0o644)

    #expect(
      starter().readiness(of: Self.agent) == .notReady(reason: "session_unclear"),
      "nobody is sure after an unusable file")
    #expect(log.categories == ["sessions_unreadable"], "said")
  }

  // MARK: - Start

  private func reservation(_ session: String = "s-1") -> Reservation {
    Reservation(start: 5, agent: Self.agent, sessionID: session)
  }

  @Test func test_aStart_postsTheFixedLineToThatProcess() throws {
    try files.write(record(number: try switchOn()))

    let outcome = starter().start(reservation())

    #expect(outcome == .posted, "posted")
    let posted = try #require(poster.posts.first, "one line was posted")
    #expect(posted.path == "/tmp/inbox-1", "address")
    #expect(posted.process == ClientProcess(id: 100, startMilliseconds: 7), "process")
    let line = try #require(String(data: posted.line, encoding: .utf8), "it is text")
    #expect(line.hasSuffix("\n") && !line.dropLast().contains("\n"), "one line")
    let object = try #require(
      try JSONSerialization.jsonObject(with: posted.line) as? [String: Any], "it is a JSON object")
    let message = try #require(object["message"] as? [String: String], "it has a message")
    #expect(object["type"] as? String == "user", "kind")
    #expect(
      message == ["role": "user", "content": "Mail is waiting. Run your mail command."],
      "nothing of the mail is in it")
  }

  /// Between the look and the post the session may have moved on.
  @Test func test_aSessionThatTookUpATurnMeanwhile_getsNoLine() throws {
    let number = try switchOn()
    try files.write(record(number: number))
    let starter = starter()
    #expect(
      starter.readiness(of: Self.agent) == .ready(sessionID: "s-1", quietSince: Self.since),
      "ready before the turn")
    try files.write(record(number: number, turn: .busy, end: nil))

    #expect(
      starter.start(reservation()) == .notPosted(reason: "turn_open"),
      "the second look sees the turn")
    #expect(poster.posts.isEmpty, "nothing sent")
  }

  @Test func test_anotherSessionThanTheAdmittedOne_getsNoLine() throws {
    try files.write(record("s-2", number: try switchOn()))

    #expect(
      starter().start(reservation()) == .notPosted(reason: "session_changed"),
      "admitted for another session")
    #expect(poster.posts.isEmpty, "nothing sent")
  }

  @Test(arguments: [PostOutcome.notPosted(reason: "refused"), .notKnown])
  func test_whatThePosterSays_isTheOutcome(_ said: PostOutcome) throws {
    try files.write(record(number: try switchOn()))
    poster.outcome = said

    #expect(starter().start(reservation()) == said)
  }

  @Test func test_aStartCannotBeStopped() {
    #expect(starter().stop(start: 5) == .cannotBeStopped, "a posted line cannot be taken back")
    #expect(starter().kind == .wake, "it wakes")
  }
}

private struct Processes: ProcessInspecting {
  let starts: [Int32: Int64]

  init(_ starts: [Int32: Int64]) { self.starts = starts }

  func process(of id: Int32) -> RunningProcess? {
    starts[id].map { RunningProcess(startMilliseconds: $0, userID: getuid()) }
  }
}

private final class SpyPoster: InboxPosting, @unchecked Sendable {
  struct Post {
    let line: Data
    let path: String
    let process: ClientProcess
  }

  var outcome = PostOutcome.posted
  private(set) var posts: [Post] = []

  func post(_ line: Data, to path: String, expecting process: ClientProcess) -> PostOutcome {
    posts.append(Post(line: line, path: path, process: process))
    return outcome
  }
}

private final class SpyLog: StartLogging {
  private(set) var categories: [String] = []

  func note(_ category: String, agent: PrincipalID?, start: Int64?) { categories.append(category) }
}
