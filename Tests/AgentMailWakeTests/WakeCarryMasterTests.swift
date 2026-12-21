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

/// The carry rule against a settings file that names the agents, as a person writes it.
struct WakeCarryMasterTests {
  private let folder = TemporaryFolder()
  private let screen = Screen()
  private let list = Source()
  private let file = Source()

  private func master(aliceMode: String) throws -> MasterFile {
    func agent(_ name: String, _ mode: String, _ id: String) -> String {
      """
      "\(name)":{"family":"f","mode":"\(mode)","state_dir":"\(folder.path)/s/\(name)",
        "file":{"format":"markdown-headers","arrow":"->","mailbox":"\(folder.path)/\(name).md",
          "role":"\(name.uppercased())","seen":"\(folder.path)/\(name).seen","lock":"\(folder.path)/\(name).lock"},
        "commline":{"binary":"/b","store":"/s","principal_id":"\(id)","token_file":"/t"}}
      """
    }
    let text = """
      {"version":1,"families":{"f":{"observer_token_file":"/o"}},
       "agents":{\(agent("alice", aliceMode, "p-alice")),\(agent("bob", "dual", "p-bob"))}}
      """
    return try MasterFile.parse(Data(text.utf8))
  }

  private func engine(_ master: MasterFile) -> WakeEngine {
    let (list, file) = (self.list, self.file)
    return WakeEngine(
      WakeDependencies(
        loadMaster: { master }, loadConfig: { nil }, makeListSource: { _ in list },
        makeFileSource: { _ in file }, notifier: screen,
        stateStore: WakeStateStore(path: folder.file("w/state.json")),
        heartbeat: HeartbeatFile(path: folder.file("w/heartbeat.json")),
        log: WakeLog(path: folder.file("w/log"))))
  }

  private func row(_ key: String, _ name: String, _ source: String, _ pending: Int) -> SourceRow {
    SourceRow(
      key: key, name: name, family: "f", source: source, pending: pending, delivery: .nothing,
      client: nil, sessionOpen: false, busySince: nil)
  }

  private func drive(_ engine: WakeEngine, _ minutes: Range<Int>) async {
    for minute in minutes {
      _ = await engine.tick(now: start.addingTimeInterval(Double(minute) * 60))
    }
  }

  private func brokenMailbox(of name: String) -> SourceReading {
    SourceReading(problems: [
      SourceProblem(source: "file:f/\(name)", category: "mailbox_unfit", detail: name)
    ])
  }

  @Test func test_anAgentOnCommlineOnly_isToldWhileAnotherAgentsMailboxIsBroken() async throws {
    let engine = engine(try master(aliceMode: "commline"))
    list.reading = SourceReading(rows: [row("p-alice", "alice", "commline", 0)])
    file.reading = SourceReading(rows: [row("p-alice", "alice", "file", 0)])
    await drive(engine, 0..<1)
    list.reading = SourceReading(rows: [row("p-alice", "alice", "commline", 2)])
    file.reading = brokenMailbox(of: "bob")

    await drive(engine, 1..<50)

    #expect(screen.shown.contains("alice has 2 unhandled mails"), "told: \(screen.shown)")
  }

  @Test func test_anAgentThatNoLongerUsesAMailbox_isNotHeldByAProblemNamedAfterIt() async throws {
    let engine = engine(try master(aliceMode: "commline"))
    list.reading = SourceReading(rows: [row("p-alice", "alice", "commline", 0)])
    file.reading = SourceReading(rows: [row("p-alice", "alice", "file", 0)])
    await drive(engine, 0..<1)
    list.reading = SourceReading(rows: [row("p-alice", "alice", "commline", 2)])
    file.reading = brokenMailbox(of: "alice")

    await drive(engine, 1..<5)

    #expect(
      screen.shown.contains("alice has 2 unhandled mails"),
      "the settings give it no mailbox: \(screen.shown)")
  }

  @Test func test_aDualAgent_isNotToldOnHalfAPictureWhenItsOwnMailboxIsBroken() async throws {
    let engine = engine(try master(aliceMode: "dual"))
    list.reading = SourceReading(rows: [row("p-alice", "alice", "commline", 0)])
    file.reading = SourceReading(rows: [row("p-alice", "alice", "file", 0)])
    await drive(engine, 0..<1)
    list.reading = SourceReading(rows: [row("p-alice", "alice", "commline", 2)])
    file.reading = brokenMailbox(of: "alice")

    await drive(engine, 1..<5)

    #expect(screen.shown.isEmpty, "its own mailbox is the failing one: \(screen.shown)")
  }

  @Test func test_aDualAgent_isToldWhileAnotherAgentsMailboxIsBroken() async throws {
    let engine = engine(try master(aliceMode: "dual"))
    list.reading = SourceReading(rows: [row("p-alice", "alice", "commline", 0)])
    file.reading = SourceReading(rows: [row("p-alice", "alice", "file", 0)])
    await drive(engine, 0..<1)
    list.reading = SourceReading(rows: [row("p-alice", "alice", "commline", 2)])
    file.reading = SourceReading(
      rows: [row("p-alice", "alice", "file", 0)],
      problems: brokenMailbox(of: "bob").problems)

    await drive(engine, 1..<5)

    #expect(
      screen.shown.contains("alice has 2 unhandled mails"),
      "its own two counts are fresh: \(screen.shown)")
  }
}
