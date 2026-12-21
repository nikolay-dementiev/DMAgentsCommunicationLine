import AgentMailHook
import AgentMailKit
import AgentMailTestSupport
import AgentMailWake
import AgentMailWakeState
import Foundation
import Testing

private final class FakeSource: RowSource, @unchecked Sendable {
  private let lock = NSLock()
  private var reads = 0
  var reading = SourceReading()
  var count: Int { lock.withLock { reads } }

  func read() async -> SourceReading {
    lock.withLock { reads += 1 }
    return reading
  }
}

private final class SpyNotifier: Notifier, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [(title: String, body: String)] = []
  var outcome: NotifyOutcome = .shown
  var shown: [(title: String, body: String)] { lock.withLock { recorded } }

  func allowedSince(_ date: Date) -> Bool { false }

  func show(_ notice: WakeNotice) async -> NotifyOutcome {
    let title = notice.title
    let body = notice.body
    lock.withLock { recorded.append((title, body)) }
    return outcome
  }
}

private final class Box<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value
  init(_ value: Value) { stored = value }
  var value: Value {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }
}

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func row(
  _ key: String, name: String = "alice", family: String = "f", source: String = "commline",
  pending: Int = 1, delivery: Delivery = .nothing
) -> SourceRow {
  SourceRow(
    key: key, name: name, family: family, source: source, pending: pending, delivery: delivery,
    client: nil, sessionOpen: false, busySince: nil)
}

private struct World {
  let folder = TemporaryFolder()
  let list = FakeSource()
  let file = FakeSource()
  let notifier = SpyNotifier()
  let master: Box<Result<MasterFile, WakeFault>>
  let config = Box<Result<WakeConfig?, WakeFault>>(.success(nil))

  struct WakeFault: Error {}

  init() throws {
    let file = try MasterFile.parse(
      Data(#"{"version":1,"families":{"f":{}},"agents":{}}"#.utf8))
    master = Box(.success(file))
  }

  var heartbeatPath: String { folder.file("w/heartbeat.json") }
  var logPath: String { folder.file("w/log") }

  func engine() -> WakeEngine {
    let list = self.list
    let file = self.file
    let master = self.master
    let config = self.config
    return WakeEngine(
      WakeDependencies(
        loadMaster: { try master.value.get() }, loadConfig: { try config.value.get() },
        makeListSource: { _ in list }, makeFileSource: { _ in file }, notifier: notifier,
        stateStore: WakeStateStore(path: folder.file("w/state.json")),
        heartbeat: HeartbeatFile(path: heartbeatPath), log: WakeLog(path: logPath),
        timeZone: TimeZone(identifier: "UTC") ?? .current))
  }
}

private func drive(
  _ engine: WakeEngine, steps: Int, every seconds: Double = 60, from first: Date = start
) async -> [TickReport] {
  var reports: [TickReport] = []
  for step in 0..<steps {
    reports.append(await engine.tick(now: first.addingTimeInterval(Double(step) * seconds)))
  }
  return reports
}

struct WakeEngineTests {
  @Test func test_mailThatNothingDelivers_isToldOnceItsGraceHasPassed() async throws {
    let world = try World()
    world.list.reading = SourceReading(rows: [row("p1")])
    let engine = world.engine()

    let first = await engine.tick(now: start)
    let late = await engine.tick(now: start.addingTimeInterval(120))
    let again = await engine.tick(now: start.addingTimeInterval(135))

    #expect(first.notice == nil, "inside the grace")
    #expect(late.notice?.title == "alice has 1 unhandled mail", "after the grace")
    #expect(again.notice == nil, "not told twice")
    #expect(world.notifier.shown.count == 1, "one notification reached the person")
  }

  @Test func test_everyTickWithAMasterWritesTheHeartbeat_andNoMasterDoesNot() async throws {
    let world = try World()
    let engine = world.engine()

    _ = await engine.tick(now: start)
    #expect(HeartbeatFile(path: world.heartbeatPath).state(now: start) == .fresh, "alive")

    try FileManager.default.removeItem(atPath: world.heartbeatPath)
    world.master.value = .failure(World.WakeFault())
    let report = await engine.tick(now: start.addingTimeInterval(15))
    #expect(HeartbeatFile(path: world.heartbeatPath).state(now: start) == .absent, "not looking")
    #expect(report.problems.map(\.category) == ["master_unreadable"], "and it says why")
  }

  @Test func test_whenTheMasterCannotBeRead_timePassesForNobody() async throws {
    let world = try World()
    world.list.reading = SourceReading(rows: [row("p1")])
    let engine = world.engine()
    _ = await engine.tick(now: start)

    world.master.value = .failure(World.WakeFault())
    let broken = await engine.tick(now: start.addingTimeInterval(121))

    #expect(broken.notice == nil, "no notice on counts that nobody can vouch for")
    #expect(world.notifier.shown.isEmpty, "nothing was shown")
  }

  @Test func test_theListIsReadOncePerMinute_theFilesEveryTick() async throws {
    let world = try World()
    let engine = world.engine()

    for step in 0..<5 { _ = await engine.tick(now: start.addingTimeInterval(Double(step) * 15)) }
    _ = await engine.tick(now: start.addingTimeInterval(60))

    #expect(world.list.count == 2, "ticks at 0 and 60 read the list")
    #expect(world.file.count == 6, "every tick reads the files")
  }

  @Test func test_aWaiterOfEitherSource_deliversTheMail_andWithoutOneTheMailIsToldAbout()
    async throws
  {
    let withWaiter = try World()
    withWaiter.list.reading = SourceReading(rows: [row("p1", pending: 2)])
    withWaiter.file.reading = SourceReading(rows: [
      row("p1", source: "file", pending: 1, delivery: .wakes)
    ])
    let without = try World()
    without.list.reading = SourceReading(rows: [row("p1", pending: 2)])
    without.file.reading = SourceReading(rows: [row("p1", source: "file", pending: 1)])

    _ = await drive(withWaiter.engine(), steps: 6)
    _ = await drive(without.engine(), steps: 6)

    #expect(withWaiter.notifier.shown.isEmpty, "a parked waiter delivers: nobody is told")
    #expect(without.notifier.shown.count == 1, "one row for two sources, told once")
  }

  @Test func test_aPausedAgent_aPausedFamily_andAPauseOfAll_areNotToldAbout() async throws {
    for pause in [
      #""agents":{"p1":"forever"}"#, #""families":{"f":"forever"}"#, #""all":"forever""#,
      #""agents":{"other":"forever"}"#,
    ] {
      let world = try World()
      world.list.reading = SourceReading(rows: [row("p1")])
      let text = #"{"version":1,"agents":[],"notifications":{"paused":{\#(pause)}}}"#
      world.config.value = .success(try WakeConfig.parse(Data(text.utf8)))

      _ = await drive(world.engine(), steps: 6)

      #expect(
        world.notifier.shown.isEmpty == !pause.contains("other"), "pause \(pause): silent or not")
    }
  }

  @Test func test_whenThePauseEnds_theMailThatWaitedIsToldAbout() async throws {
    let world = try World()
    world.list.reading = SourceReading(rows: [row("p1")])
    let end = Int((start.timeIntervalSince1970 + 300) * 1000)
    let text = #"{"version":1,"agents":[],"notifications":{"paused":{"all":\#(end)}}}"#
    world.config.value = .success(try WakeConfig.parse(Data(text.utf8)))

    let reports = await drive(world.engine(), steps: 10)

    #expect(reports.prefix(5).allSatisfy { $0.notice == nil }, "nothing inside the pause")
    #expect(reports.suffix(5).contains { $0.notice != nil }, "told once the pause ended")
  }

  @Test func test_aSourceThatFailsForAnHour_isTold_andNothingElseAboutIt() async throws {
    let world = try World()
    world.list.reading = SourceReading(
      problems: [SourceProblem(source: "commline:f", category: "commline_unreachable", detail: "f")]
    )

    let reports = await drive(world.engine(), steps: 61)

    #expect(
      reports.last?.notice?.title == "Mail notifications are not working", "the fixed notice")
    #expect(world.notifier.shown.count == 1, "once")
  }

  @Test func test_aPauseOfAll_silencesTheFailureNoticeToo() async throws {
    let world = try World()
    world.list.reading = SourceReading(
      problems: [SourceProblem(source: "commline:f", category: "commline_unreachable", detail: "f")]
    )
    let text = #"{"version":1,"agents":[],"notifications":{"paused":{"all":"forever"}}}"#
    world.config.value = .success(try WakeConfig.parse(Data(text.utf8)))

    _ = await drive(world.engine(), steps: 62)

    #expect(world.notifier.shown.isEmpty, "everything is paused")
  }

  @Test func test_aWeekOfPausingEverything_isToldEvenThoughEverythingIsPaused() async throws {
    let world = try World()
    let text = #"{"version":1,"agents":[],"notifications":{"paused":{"all":"forever"}}}"#
    world.config.value = .success(try WakeConfig.parse(Data(text.utf8)))

    let reports = await drive(world.engine(), steps: 9, every: 86_400)

    #expect(reports.prefix(7).allSatisfy { $0.notice == nil }, "the first days are quiet")
    #expect(
      reports[7].notice?.title == "Mail notifications are paused", "after a week, one reminder")
  }

  @Test func test_aBrokenSettingsField_silencesAgentNotices_butNotTheFailureNotice() async throws {
    let world = try World()
    world.list.reading = SourceReading(rows: [row("p1")])
    let text = #"{"version":1,"agents":[],"notifications":{"detail":"loud"}}"#
    world.config.value = .success(try WakeConfig.parse(Data(text.utf8)))

    let reports = await drive(world.engine(), steps: 61)

    #expect(reports.dropLast().allSatisfy { $0.notice == nil }, "no agent notice meanwhile")
    #expect(
      reports.last?.notice?.title == "Mail notifications are not working", "but the person learns")
  }

  @Test func test_aTickWithUnreadableSettings_doesNotMakeToldMailNewAgain() async throws {
    let world = try World()
    world.list.reading = SourceReading(rows: [row("p1")])
    let engine = world.engine()
    _ = await engine.tick(now: start)
    _ = await engine.tick(now: start.addingTimeInterval(120))
    #expect(world.notifier.shown.count == 1, "the mail was told about once")

    world.config.value = .failure(World.WakeFault())
    _ = await engine.tick(now: start.addingTimeInterval(135))
    world.config.value = .success(nil)
    var later: [TickReport] = []
    for seconds in [150.0, 270.0, 300.0] {
      later.append(await engine.tick(now: start.addingTimeInterval(seconds)))
    }

    #expect(
      later.allSatisfy { $0.notice == nil || $0.notice?.title != "alice has 1 unhandled mail" },
      "mail that was told about stays told after one bad read of the settings")
    #expect(world.notifier.shown.count == 1, "nothing was shown a second time")
  }

  @Test func test_aNewBatchInAnotherSource_isToldEvenThoughTheLargerCountDidNotChange() async throws
  {
    let world = try World()
    world.list.reading = SourceReading(rows: [row("p1", pending: 1)])
    let engine = world.engine()
    _ = await drive(engine, steps: 4)
    #expect(world.notifier.shown.count == 1, "the first batch")

    world.file.reading = SourceReading(rows: [row("p1", source: "file", pending: 1)])
    _ = await drive(engine, steps: 40, from: start.addingTimeInterval(240))

    #expect(world.notifier.shown.count == 2, "the file copy is its own batch")
    #expect(
      world.notifier.shown.last?.title == "alice has 1 unhandled mail",
      "a new batch, not a reminder")
  }

  @Test func test_aNotifierThatFails_isAProblem_andTheEngineGoesOn() async throws {
    let world = try World()
    world.notifier.outcome = .failed(category: "notifier_failed")
    world.list.reading = SourceReading(rows: [row("p1")])
    let engine = world.engine()

    _ = await engine.tick(now: start)
    let late = await engine.tick(now: start.addingTimeInterval(120))

    #expect(late.problems.map(\.category) == ["notifier_failed"], "the category, nothing else")
    #expect(late.shown == .failed(category: "notifier_failed"), "the outcome is kept")
  }

  @Test func test_aRestart_keepsWhatWasAlreadyToldAbout() async throws {
    let world = try World()
    world.list.reading = SourceReading(rows: [row("p1")])
    let first = world.engine()
    _ = await first.tick(now: start)
    _ = await first.tick(now: start.addingTimeInterval(120))

    let second = world.engine()
    let after = await second.tick(now: start.addingTimeInterval(135))

    #expect(after.notice == nil, "the same mail is not announced again by a new process")
    #expect(world.notifier.shown.count == 1, "one notification in all")
  }

  @Test func test_aRepeatedProblem_isLoggedOncePerHour() async throws {
    let world = try World()
    world.list.reading = SourceReading(
      problems: [SourceProblem(source: "commline:f", category: "commline_unreachable", detail: "f")]
    )
    let engine = world.engine()

    for step in 0..<10 { _ = await engine.tick(now: start.addingTimeInterval(Double(step) * 60)) }

    let text = try String(contentsOfFile: world.logPath, encoding: .utf8)
    #expect(text.split(separator: "\n").count == 1, "one line, not ten: \(text)")
    #expect(!text.contains("detail"), "no free text")
  }
}

struct WakeEngineReviewTests {
  @Test func test_anAgentThatHandledItsMailSinceTheListing_isNotToldAbout() async throws {
    let world = try World()
    world.list.reading = SourceReading(rows: [row("p1")])
    let engine = world.engine()
    _ = await engine.tick(now: start)
    _ = await engine.tick(now: start.addingTimeInterval(90))
    let reads = world.list.count

    world.list.reading = SourceReading(rows: [row("p1", pending: 0)])
    let report = await engine.tick(now: start.addingTimeInterval(130))

    #expect(report.notice == nil, "the fresh listing says nothing waits")
    #expect(world.notifier.shown.isEmpty, "the person was not disturbed")
    #expect(world.list.count == reads + 1, "the list was read again before the notice")
  }

  @Test func test_aNoticeThatStandsAfterTheSecondListing_isShown() async throws {
    let world = try World()
    world.list.reading = SourceReading(rows: [row("p1")])
    let engine = world.engine()
    _ = await engine.tick(now: start)
    _ = await engine.tick(now: start.addingTimeInterval(90))
    let reads = world.list.count

    let report = await engine.tick(now: start.addingTimeInterval(130))

    #expect(report.notice?.title == "alice has 1 unhandled mail", "still waiting")
    #expect(world.list.count == reads + 1, "one more reading, not more")
  }

  @Test func test_aHeartbeatThatCannotBeWritten_isAProblemAndNotSilence() async throws {
    let world = try World()
    try FileManager.default.createDirectory(
      atPath: world.heartbeatPath + "/occupied", withIntermediateDirectories: true)
    let engine = world.engine()

    let report = await engine.tick(now: start)

    #expect(
      report.problems.map(\.category).contains("heartbeat_not_written"), "named: \(report.problems)"
    )
  }

  @Test func test_theStateSaysWhatWasWatched_andWhatWasNot() async throws {
    let world = try World()
    world.list.reading = SourceReading(
      rows: [row("p1"), row("p2", name: "bob")],
      problems: [SourceProblem(source: "commline:f", category: "commline_unreachable", detail: "f")]
    )
    world.file.reading = SourceReading(rows: [row("f/carl", name: "carl", source: "file")])
    let engine = world.engine()

    _ = await engine.tick(now: start)
    let watch = WakeStateStore(path: world.folder.file("w/state.json")).load().state.watch

    #expect(watch.agents == 3, "alice, bob and carl")
    #expect(watch.commline == 2 && watch.file == 1, "by source")
    #expect(watch.families == ["f": 3], "by family")
    #expect(watch.problems == ["commline_unreachable commline:f"], "and the one problem")
    #expect(watch.reasons.isEmpty, "a problem is not a reason for not watching")
  }

  @Test func test_aFamilyWithNoAgentWatched_isSaidSo() async throws {
    let world = try World()
    let engine = world.engine()

    _ = await engine.tick(now: start)
    let watch = WakeStateStore(path: world.folder.file("w/state.json")).load().state.watch

    #expect(watch.agents == 0, "nobody")
    #expect(watch.reasons == ["family f: no agent is watched"], "and the family is named")
  }

  @Test func test_anAgentThatIsGone_isForgottenAtOnce_whileAnotherSourceFails() async throws {
    let world = try World()
    world.list.reading = SourceReading(rows: [row("p1")])
    world.file.reading = SourceReading(rows: [row("f/carl", name: "carl", source: "file")])
    let engine = world.engine()
    _ = await engine.tick(now: start)
    let path = world.folder.file("w/state.json")
    #expect(WakeStateStore(path: path).load().state.agents.keys.contains("f/carl"), "known")

    world.file.reading = SourceReading()
    world.list.reading = SourceReading(
      problems: [SourceProblem(source: "commline:f", category: "commline_unreachable", detail: "f")]
    )
    _ = await engine.tick(now: start.addingTimeInterval(60))

    let agents = WakeStateStore(path: path).load().state.agents.keys.sorted()
    #expect(agents == ["p1"], "p1 is frozen by its failing source, carl is gone for good")
  }
}
