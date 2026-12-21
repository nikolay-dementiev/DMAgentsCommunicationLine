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

struct WakeTokenTests {
  /// A family without an observer token is not watched on that channel; its mailboxes still are.
  @Test func test_theObserverTokenIsTakenAway_theFileMailIsStillTold() async throws {
    let folder = TemporaryFolder()
    let (list, file, screen) = (Source(), Source(), Screen())
    let text = """
      {"version":1,"families":{"f":{}},"agents":{"alice":{"family":"f","mode":"dual","state_dir":"/x/s",
        "file":{"format":"markdown-headers","arrow":"->","mailbox":"/x/a.md","role":"ALICE","seen":"/x/a.seen",
          "lock":"/x/a.lock"},
        "commline":{"binary":"/b","store":"/s","principal_id":"p","token_file":"/t"}}}}
      """
    let master = try MasterFile.parse(Data(text.utf8))
    let engine = WakeEngine(
      WakeDependencies(
        loadMaster: { master }, loadConfig: { nil }, makeListSource: { _ in list },
        makeFileSource: { _ in file }, notifier: screen,
        stateStore: WakeStateStore(path: folder.file("w/state.json")),
        heartbeat: HeartbeatFile(path: folder.file("w/heartbeat.json")),
        log: WakeLog(path: folder.file("w/log"))))
    func row(_ source: String, _ pending: Int) -> SourceRow {
      SourceRow(
        key: "p", name: "alice", family: "f", source: source, pending: pending, delivery: .nothing,
        client: nil, sessionOpen: false, busySince: nil)
    }
    list.reading = SourceReading(rows: [row("commline", 0)])
    file.reading = SourceReading(rows: [row("file", 0)])
    _ = await engine.tick(now: start)
    list.reading = SourceReading(
      problems: [SourceProblem(source: "commline:f", category: "no_observer_token", detail: "f")])
    file.reading = SourceReading(rows: [row("file", 3)])

    for minute in 1..<40 {
      _ = await engine.tick(now: start.addingTimeInterval(Double(minute) * 60))
    }

    #expect(
      screen.shown.contains("alice has 3 unhandled mails"),
      "the mailbox is readable: \(screen.shown)")
  }
}
