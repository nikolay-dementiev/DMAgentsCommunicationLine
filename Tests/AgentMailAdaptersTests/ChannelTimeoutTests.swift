import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

private struct Clock1: WallClock { func nowMs() -> Int64 { 1 } }

private final class Events: EventLog, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String] = []
  var kinds: [String] { lock.withLock { items } }
  func record(_ event: Event) { lock.withLock { items.append(event.kind) } }
}

@Suite struct ChannelTimeoutTests {
  /// A `commline` that accepts the call and never answers, like a service that stopped reading.
  private func hangingCommline(in folder: TemporaryFolder) -> String {
    let path = folder.write("hang/commline", "#!/bin/sh\nexec sleep 300\n", mode: 0o700)
    return path
  }

  @Test func aHungCommlineDoesNotDelayTheFileItemsAndIsReportedOnce() async throws {
    let folder = TemporaryFolder()
    folder.write("box/MAILBOX.md", "")
    _ = try await makeChannel(folder, role: "ALPHA").deliver(mail(idA), to: bob)
    let peers = [alice, bob]
    let file = makeChannel(folder, role: "BETA")
    let commline = CommlineChannel(
      config: AgentSettings.CommlineChannel(
        binary: hangingCommline(in: folder), store: folder.file("store"), principalID: "pid-bob",
        tokenFile: folder.file("none.token")),
      peers: peers, runner: FoundationProcessRunner(), timeout: .seconds(300))
    let set = ChannelSet(
      channels: [file, commline], peers: peers,
      outbox: JSONOutbox(directory: folder.file("o")),
      ledger: JSONLLedger(path: folder.file("l.jsonl"), lockPath: folder.file("l.lock")),
      events: Events(), clock: Clock1(), timeout: .seconds(1))

    let started = ContinuousClock.now
    let report = try await set.inbox()
    let elapsed = started.duration(to: .now)

    // A hang guard: far above the 1 s timeout so a loaded machine cannot trip it, and far below the
    // 300 s the commline call itself would take if the per-channel timeout did not apply.
    #expect(elapsed < .seconds(100), "returned long before the call could finish: \(elapsed)")
    #expect(report.items.map(\.key.value) == [idA], "the file item is listed")
    #expect(report.degraded.count == 1, "exactly one degraded line: \(report.degraded)")
    #expect(report.degraded.first?.channel == .commline, "it names commline")
    #expect(
      report.degraded.first?.reason == "timed out after 1s",
      "the configured 1 s limit is the one that ran out: \(report.degraded)")
    #expect(report.exitStatus == .degraded, "exit 4")
  }
}
