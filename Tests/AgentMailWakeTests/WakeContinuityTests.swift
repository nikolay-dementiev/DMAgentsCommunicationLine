// Continuity of the decision across failing sources, retired families and woken agents.
import AgentMailHook
import AgentMailKit
import AgentMailTestSupport
import AgentMailWake
import AgentMailWakeState
import Foundation
import Testing

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private final class Source: RowSource, @unchecked Sendable {
  var reading = SourceReading()
  func read() async -> SourceReading { reading }
}

private final class Screen: Notifier, @unchecked Sendable {
  var shown: [String] = []
  func allowedSince(_ date: Date) -> Bool { false }

  func show(_ notice: WakeNotice) async -> NotifyOutcome {
    let title = notice.title
    shown.append(title)
    return .shown
  }
}

private func row(_ source: String = "commline", pending: Int = 1, delivery: Delivery = .nothing)
  -> SourceRow
{
  SourceRow(
    key: "p1", name: "alice", family: "f", source: source, pending: pending, delivery: delivery,
    client: nil, sessionOpen: false, busySince: nil)
}

private let down = SourceProblem(
  source: "commline:f", category: "commline_unreachable", detail: "f")

struct WakeContinuityTests {
  private let folder = TemporaryFolder()
  private let list = Source()
  private let file = Source()
  private let screen = Screen()

  private func engine() throws -> WakeEngine {
    let master = try MasterFile.parse(
      Data(#"{"version":1,"families":{"f":{}},"agents":{}}"#.utf8))
    let (list, file) = (self.list, self.file)
    return WakeEngine(
      WakeDependencies(
        loadMaster: { master }, loadConfig: { nil }, makeListSource: { _ in list },
        makeFileSource: { _ in file }, notifier: screen,
        stateStore: WakeStateStore(path: folder.file("w/state.json")),
        heartbeat: HeartbeatFile(path: folder.file("w/heartbeat.json")),
        log: WakeLog(path: folder.file("w/log"))))
  }

  /// One message the agent keeps open over several short turns: one notice, then reminders.
  @Test func test_continuity1_shortTurnsWithTheSameMail_areOneBatch() {
    var state = AgentState()
    var told: [String] = []
    for minute in 0..<60 {
      let now = start.addingTimeInterval(Double(minute) * 60)
      let delivery: Delivery = minute % 5 == 0 ? .turnEnd(reportedAt: now) : .nothing
      let (action, next) = WakeDecision.decide(
        AgentObservation(pending: ["commline": 1], delivery: delivery, paused: false),
        state: state, now: now, slept: false)
      state = next
      if action != .none { told.append("\(minute):\(action)") }
    }
    #expect(told.filter { $0.hasSuffix("notify") }.count == 1, "one batch, one notice: \(told)")
    #expect(told.count <= 2, "and at most one reminder in this hour: \(told)")
  }

  /// One failed listing (a restart of the service) does not announce the same mail again.
  @Test func test_continuity2_oneFailedListing_doesNotTellTheSameMailAgain() async throws {
    let engine = try engine()
    list.reading = SourceReading(rows: [row()])
    for minute in 0..<4 {
      _ = await engine.tick(now: start.addingTimeInterval(Double(minute) * 60))
    }
    #expect(screen.shown.count == 1, "told once: \(screen.shown)")

    list.reading = SourceReading(problems: [down])
    _ = await engine.tick(now: start.addingTimeInterval(240))
    list.reading = SourceReading(rows: [row()])
    for minute in 5..<12 {
      _ = await engine.tick(now: start.addingTimeInterval(Double(minute) * 60))
    }

    #expect(screen.shown.count == 1, "the same mail is not news after a gap: \(screen.shown)")
  }

  /// The same for one source of a dual agent: a missing count is not a count of zero.
  @Test func test_continuity3_oneSourceOfTwoFailsForATick_isNotANewBatch() async throws {
    let engine = try engine()
    list.reading = SourceReading(rows: [row()])
    file.reading = SourceReading(rows: [row("file")])
    for minute in 0..<4 {
      _ = await engine.tick(now: start.addingTimeInterval(Double(minute) * 60))
    }
    file.reading = SourceReading(problems: [
      SourceProblem(source: "file:f/alice", category: "mailbox_unreadable", detail: "alice")
    ])
    _ = await engine.tick(now: start.addingTimeInterval(240))
    file.reading = SourceReading(rows: [row("file")])
    for minute in 5..<34 {
      _ = await engine.tick(now: start.addingTimeInterval(Double(minute) * 60))
    }

    #expect(
      screen.shown == ["alice has 1 unhandled mail", "Still waiting: alice (1 mail)"],
      "one notice and its reminder, no second batch: \(screen.shown)")
  }

  /// Woken, read and acknowledged at once, still working; then new mail. (A woken agent gets the long wait for its next mail too.)
  @Test func test_continuity4_aWokenAgentThatHandledItsMail_isStillGivenTheLongGrace() {
    var state = AgentState()
    var told: [Int] = []
    for minute in 0..<60 {
      let pending = minute < 5 ? 0 : minute < 7 ? 1 : minute < 10 ? 0 : 1
      let delivery: Delivery = minute < 5 ? .wakes : .nothing
      let (action, next) = WakeDecision.decide(
        AgentObservation(pending: ["commline": pending], delivery: delivery, paused: false),
        state: state, now: start.addingTimeInterval(Double(minute) * 60), slept: false)
      state = next
      if action != .none { told.append(minute) }
    }
    #expect((told.first ?? 99) >= 35, "30 minutes from the wake at minute 5: \(told)")
  }
}

struct WakeStateUpgradeTests {
  @Test func test_aStateFileWithoutTheProblemsField_isStillUnderstood() throws {
    let folder = TemporaryFolder()
    let json = """
      {"version":1,"agents":{},"notificationTimes":[],"heldBack":0,"failures":{},
       "watch":{"agents":2,"commline":2,"file":0,"families":{"f":2},"reasons":[]}}
      """
    folder.write("state.json", json)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: folder.file("state.json"))

    let loaded = WakeStateStore(path: folder.file("state.json")).load()

    #expect(loaded.note == nil, "no reset: \(loaded.note ?? "")")
    #expect(loaded.state.watch.agents == 2, "and what it said is kept")
  }
}
