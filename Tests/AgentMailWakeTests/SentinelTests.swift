import AgentMailHook
import AgentMailKit
import AgentMailTestSupport
import AgentMailWake
import AgentMailWakeState
import Foundation
import Testing

private final class Screen: Notifier, @unchecked Sendable {
  private let lock = NSLock()
  private var texts: [String] = []
  var shown: [String] { lock.withLock { texts } }

  func allowedSince(_ date: Date) -> Bool { false }

  func show(_ notice: WakeNotice) async -> NotifyOutcome {
    let title = notice.title
    let body = notice.body
    lock.withLock { texts.append(title + "\n" + body) }
    return .shown
  }
}

private let sentinels = ["SENDER_SENTINEL", "SUBJECT_SENTINEL", "BODY_SENTINEL"]

struct SentinelTests {
  @Test func test_theTextOfMail_reachesNoNotification_noLog_noState_noStatus() async throws {
    let folder = TemporaryFolder()
    folder.write(
      "box/MAILBOX.md",
      """
      ## 2026-12-19 10:00 [SENDER_SENTINEL -> RALICE: INFO] SUBJECT_SENTINEL $(touch /tmp/x)
      BODY_SENTINEL "; do shell script "x"
      """)
    let master = try MasterFile.parse(
      Data(
        """
        {"version":1,"families":{"fam":{}},"agents":{"alice":{"family":"fam","mode":"file",
        "state_dir":"\(folder.file("state"))","file":{"format":"markdown-headers","arrow":"->",
        "mailbox":"\(folder.file("box/MAILBOX.md"))","role":"RALICE",
        "seen":"\(folder.file("box/seen"))","lock":"\(folder.file("box/lock"))"}}}}
        """.utf8))
    let screen = Screen()
    let engine = WakeEngine(
      WakeDependencies(
        loadMaster: { master }, loadConfig: { nil },
        makeListSource: { _ in EmptySource() }, makeFileSource: { FileSource(master: $0) },
        notifier: screen, stateStore: WakeStateStore(path: folder.file("w/state.json")),
        heartbeat: HeartbeatFile(path: folder.file("w/heartbeat.json")),
        log: WakeLog(path: folder.file("w/log"))))
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    var reports: [TickReport] = []
    for step in 0..<4 {
      reports.append(await engine.tick(now: start.addingTimeInterval(Double(step) * 60)))
    }

    #expect(screen.shown.count == 1, "the mail was seen and told once: \(screen.shown)")
    #expect(
      screen.shown.first?.hasPrefix("alice has 1 unhandled mail") == true,
      "by name: \(screen.shown)")
    var everything = screen.shown.joined(separator: "\n")
    for name in ["w/state.json", "w/heartbeat.json", "w/log"] {
      everything += (try? String(contentsOfFile: folder.file(name), encoding: .utf8)) ?? ""
    }
    everything += reports.flatMap(\.problems).map { "\($0.source) \($0.category) \($0.detail)" }
      .joined()
    for word in sentinels + ["touch", "shell script"] {
      #expect(!everything.contains(word), "\(word) is nowhere in what the program writes or shows")
    }
  }
}

private struct EmptySource: RowSource {
  func read() async -> SourceReading { SourceReading() }
}
