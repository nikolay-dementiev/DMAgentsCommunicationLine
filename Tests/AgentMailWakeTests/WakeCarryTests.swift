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

private final class Settings: @unchecked Sendable {
  struct Unreadable: Error {}
  var master: MasterFile?
  func load() throws -> MasterFile {
    guard let master else { throw Unreadable() }
    return master
  }
}

/// What an agent keeps, and what it must not keep, when something around it fails.
struct WakeCarryTests {
  private let folder = TemporaryFolder()
  private let screen = Screen()
  private let list = Source()
  private let file = Source()
  private let settings = Settings()

  private func makeEngine() throws -> WakeEngine {
    settings.master = try MasterFile.parse(
      Data(#"{"version":1,"families":{"f":{}},"agents":{}}"#.utf8))
    let (list, file, settings) = (self.list, self.file, self.settings)
    return WakeEngine(
      WakeDependencies(
        loadMaster: { try settings.load() }, loadConfig: { nil }, makeListSource: { _ in list },
        makeFileSource: { _ in file }, notifier: screen,
        stateStore: WakeStateStore(path: folder.file("w/state.json")),
        heartbeat: HeartbeatFile(path: folder.file("w/heartbeat.json")),
        log: WakeLog(path: folder.file("w/log"))))
  }

  private func row(_ key: String, _ source: String, _ pending: Int) -> SourceRow {
    SourceRow(
      key: key, name: key, family: "f", source: source, pending: pending, delivery: .nothing,
      client: nil, sessionOpen: false, busySince: nil)
  }

  private func drive(_ engine: WakeEngine, _ minutes: Range<Int>) async {
    for minute in minutes {
      _ = await engine.tick(now: start.addingTimeInterval(Double(minute) * 60))
    }
  }

  /// The agent no longer has a file mailbox; the broken one belongs to somebody else.
  @Test func test_anAgentThatLeftItsMailbox_isNotSilencedByTheBrokenMailboxOfAnother() async throws
  {
    let engine = try makeEngine()
    list.reading = SourceReading(rows: [row("alice", "commline", 0)])
    file.reading = SourceReading(rows: [row("alice", "file", 0)])
    await drive(engine, 0..<1)
    list.reading = SourceReading(rows: [row("alice", "commline", 2)])
    file.reading = SourceReading(
      problems: [SourceProblem(source: "file:f/bob", category: "mailbox_unfit", detail: "bob")])

    await drive(engine, 1..<50)

    #expect(
      screen.shown.contains("alice has 2 unhandled mails"),
      "its only channel works: \(screen.shown)"
    )
  }

  @Test func test_settingsUnreadableForAWhile_theSameMailIsNotToldAgain() async throws {
    let engine = try makeEngine()
    list.reading = SourceReading(rows: [row("alice", "commline", 1)])
    await drive(engine, 0..<4)
    #expect(screen.shown == ["alice has 1 unhandled mail"], "told: \(screen.shown)")
    let master = settings.master
    settings.master = nil
    await drive(engine, 4..<7)
    settings.master = master

    await drive(engine, 7..<15)

    #expect(screen.shown == ["alice has 1 unhandled mail"], "still told once: \(screen.shown)")
  }
}
