import AgentMailAdapters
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
  var outcome: NotifyOutcome = .shown
  var allowed = false
  func allowedSince(_ date: Date) -> Bool { allowed }

  func show(_ notice: WakeNotice) async -> NotifyOutcome {
    let title = notice.title
    let body = notice.body
    shown.append(title + " | " + body)
    return outcome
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

struct WakeOutageTests {
  private let folder = TemporaryFolder()
  private let list = Source()
  private let file = Source()
  private let screen = Screen()

  private func dependencies() throws -> WakeDependencies {
    let master = try MasterFile.parse(
      Data(#"{"version":1,"families":{"f":{}},"agents":{}}"#.utf8))
    let (list, file) = (self.list, self.file)
    return WakeDependencies(
      loadMaster: { master }, loadConfig: { nil }, makeListSource: { _ in list },
      makeFileSource: { _ in file }, notifier: screen,
      stateStore: WakeStateStore(path: folder.file("w/state.json")),
      heartbeat: HeartbeatFile(path: folder.file("w/heartbeat.json")),
      log: WakeLog(path: folder.file("w/log")))
  }

  private func drive(_ engine: WakeEngine, _ minutes: Range<Int>) async {
    for minute in minutes {
      _ = await engine.tick(now: start.addingTimeInterval(Double(minute) * 60))
    }
  }

  /// A dual agent in a hooked turn; the listing fails for ten minutes; nothing new arrived.
  @Test func test_dualAgentMidTurn_listingDown_isNotTold() async throws {
    let engine = WakeEngine(try dependencies())
    list.reading = SourceReading(rows: [row(delivery: .turnEnd(reportedAt: start))])
    file.reading = SourceReading(rows: [row("file")])
    await drive(engine, 0..<3)
    list.reading = SourceReading(problems: [down])
    await drive(engine, 3..<13)
    #expect(
      screen.shown.isEmpty, "the turn still delivers; only the listing is gone: \(screen.shown)")
  }

  /// Dual agent, the commline copy was handled while the listing was down, the file count is 0.
  @Test func test_dualAgentHandledAll_listingDown_staleCountIsNotTold() async throws {
    let engine = WakeEngine(try dependencies())
    list.reading = SourceReading(rows: [row()])
    file.reading = SourceReading(rows: [row("file")])
    await drive(engine, 0..<1)
    list.reading = SourceReading(problems: [down])
    file.reading = SourceReading(rows: [row("file", pending: 0)])
    await drive(engine, 1..<20)
    #expect(screen.shown.isEmpty, "an old count is no reason to call the person: \(screen.shown)")
  }

  /// Commline agent, listing down for 20 minutes, then back with the same mail: told once, with its grace.
  @Test func test_commlineAgent_longOutage() async throws {
    let engine = WakeEngine(try dependencies())
    list.reading = SourceReading(rows: [row()])
    await drive(engine, 0..<5)
    #expect(screen.shown.count == 1, "told: \(screen.shown)")
    list.reading = SourceReading(problems: [down])
    await drive(engine, 5..<25)
    list.reading = SourceReading(rows: [row()])
    await drive(engine, 25..<31)
    #expect(screen.shown.count == 1, "no second notice before the half hour: \(screen.shown)")
  }

  /// A notifier that fails is visible in `status`.
  @Test func test_aNotificationThatCouldNotBeShown_isInTheState() async throws {
    let deps = try dependencies()
    screen.outcome = .failed(category: "notifier_failed")
    let engine = WakeEngine(deps)
    list.reading = SourceReading(rows: [row()])
    await drive(engine, 0..<4)
    let data = try String(contentsOfFile: folder.file("w/state.json"), encoding: .utf8)
    #expect(screen.shown.count > 1, "nobody was told, so it is tried again: \(screen.shown)")
    #expect(data.contains("notifier"), "status can only show what the state holds: \(data)")
  }

  /// A refusal only the person can lift does not start the program at every tick, and the mail is
  /// told once the system allows it.
  @Test func test_aRefusedPermission_isAskedOnce_thenToldOnceItIsAllowed() async throws {
    let deps = try dependencies()
    screen.outcome = .failed(category: "permission_denied")
    let engine = WakeEngine(deps)
    list.reading = SourceReading(rows: [row()])
    await drive(engine, 0..<6)
    #expect(screen.shown.count == 1, "one attempt within the hour: \(screen.shown)")

    screen.outcome = .shown
    screen.allowed = true
    await drive(engine, 6..<12)

    #expect(screen.shown.count == 2, "told once it works, and once only: \(screen.shown)")
  }

  /// A post can reach the screen and still be reported as failed, so it is not repeated at
  /// every tick.
  @Test func test_aNotificationThatKeepsFailing_isTriedTwice_thenAfterAQuarterOfAnHour()
    async throws
  {
    let deps = try dependencies()
    screen.outcome = .failed(category: "not_started")
    let engine = WakeEngine(deps)
    list.reading = SourceReading(rows: [row()])
    await drive(engine, 0..<12)
    #expect(screen.shown.count == 2, "one retry at the next tick: \(screen.shown)")

    await drive(engine, 12..<22)

    #expect(screen.shown.count == 3, "and one more after a quarter of an hour: \(screen.shown)")
  }

  /// A person who uses commline without the settings file of the mail programs.
  @Test func test_aPersonWithoutTheMailSettings_readsWhyNobodyIsWatched() async throws {
    let paths = WakePaths(home: folder.file("home"))
    let load: @Sendable () throws -> MasterFile = {
      try MasterStore(
        directory: paths.settingsDir, writer: AtomicMasterWriter(), clock: SystemWallClock()
      ).load().file
    }
    let engine = WakeEngine(
      WakeDependencies(
        loadMaster: load, loadConfig: { nil }, makeListSource: { _ in Source() },
        makeFileSource: { _ in Source() }, notifier: screen,
        stateStore: WakeStateStore(path: paths.state),
        heartbeat: HeartbeatFile(path: paths.heartbeat), log: WakeLog(path: paths.log)))
    let now = Date()
    for minute in 0..<3 { _ = await engine.tick(now: now.addingTimeInterval(Double(minute) * 60)) }
    let app = WakeApp(
      WakeAppDependencies(
        paths: paths, now: { now.addingTimeInterval(130) }, notifier: screen, loadMaster: load))
    let text = await app.run(["status"]).stdout
    #expect(text.contains("agents_settings.json"), "names the file that is missing")
  }
}
