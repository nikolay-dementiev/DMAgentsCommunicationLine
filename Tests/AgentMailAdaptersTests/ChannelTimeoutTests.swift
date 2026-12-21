import AgentMailCommlineChannel
import AgentMailShared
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

/// Limits that end only when the test says so, so a limit never depends on the speed of the machine.
private final class ManualLimits: @unchecked Sendable {
  private let lock = NSLock()
  private var nextID = 0
  private var begunCount = 0
  private var waiting: [Int: CheckedContinuation<Void, Error>] = [:]
  private var cancelled: Set<Int> = []

  var begun: Int { lock.withLock { begunCount } }
  var running: Int { lock.withLock { waiting.count } }

  func sleep(for _: Duration) async throws {
    let id = lock.withLock { () -> Int in
      nextID += 1
      begunCount += 1
      return nextID
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, Error>) in
        let early = lock.withLock { () -> Bool in
          if cancelled.remove(id) != nil { return true }
          waiting[id] = continuation
          return false
        }
        if early { continuation.resume(throwing: CancellationError()) }
      }
    } onCancel: {
      let taken = lock.withLock { () -> CheckedContinuation<Void, Error>? in
        if let continuation = waiting.removeValue(forKey: id) { return continuation }
        cancelled.insert(id)
        return nil
      }
      taken?.resume(throwing: CancellationError())
    }
  }

  /// Ends every limit that is running.
  func end() {
    let all = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
      defer { waiting = [:] }
      return Array(waiting.values)
    }
    all.forEach { $0.resume() }
  }
}

/// Tells a test when the file channel has listed its items.
private final class AnsweringChannel: Channel, @unchecked Sendable {
  private let inner: any Channel
  private let lock = NSLock()
  private var listed = false
  var hasListed: Bool { lock.withLock { listed } }
  var id: ChannelID { inner.id }

  init(_ inner: any Channel) { self.inner = inner }

  func deliver(_ mail: OutgoingMail, to peer: Peer) async throws -> DeliveryResult {
    try await inner.deliver(mail, to: peer)
  }
  func pending() async throws -> [ChannelCopy] {
    defer { lock.withLock { listed = true } }
    return try await inner.pending()
  }
  func readCopy(_ copy: ChannelCopy) async throws -> ChannelCopy { try await inner.readCopy(copy) }
  func acknowledge(handled: LedgerSnapshot) async throws -> [ItemKey] {
    try await inner.acknowledge(handled: handled)
  }
  func probe() async throws { try await inner.probe() }
}

@Suite(.timeLimit(.minutes(10))) struct ChannelTimeoutTests {
  /// A `commline` that accepts the call and never answers, like a service that stopped reading. It
  /// writes its process id to `started` first, so a test knows the call is really hanging.
  private func hangingCommline(in folder: TemporaryFolder, started: String) -> String {
    folder.write(
      "hang/commline",
      "#!/bin/sh\necho $$ > '\(started).tmp' && mv '\(started).tmp' '\(started)'\nexec sleep 3600\n",
      mode: 0o700)
  }

  @Test func aHungCommlineDoesNotDelayTheFileItemsAndIsReportedOnce() async throws {
    let folder = TemporaryFolder()
    folder.write("box/MAILBOX.md", "")
    _ = try await makeChannel(folder, role: "ALPHA").deliver(mail(idA), to: bob)
    let peers = [alice, bob]
    let started = folder.file("started")
    let file = AnsweringChannel(makeChannel(folder, role: "BETA"))
    let commline = CommlineChannel(
      config: AgentSettings.CommlineChannel(
        binary: hangingCommline(in: folder, started: started), store: folder.file("store"),
        principalID: "pid-bob", tokenFile: folder.file("none.token")),
      peers: peers, runner: FoundationProcessRunner(), timeout: .seconds(3600))
    let limits = ManualLimits()
    let set = ChannelSet(
      channels: [file, commline], peers: peers,
      outbox: JSONOutbox(directory: folder.file("o")),
      ledger: JSONLLedger(path: folder.file("l.jsonl"), lockPath: folder.file("l.lock")),
      events: Events(), clock: Clock1(), timeout: .seconds(60), family: nil,
      timer: limits.sleep(for:))

    let listing = Task { try await set.inbox() }
    // The limit ends once the program is hanging and the file channel has answered, so the one
    // that runs out is the limit of the hanging call.
    let hanging = await eventually { FileManager.default.fileExists(atPath: started) }
    let filed = await eventually { file.hasListed && limits.begun >= 2 && limits.running == 1 }
    #expect(hanging && filed, "the program hangs and the file channel has answered")
    limits.end()
    let report = try await listing.value

    #expect(report.items.map(\.key.value) == [idA], "the file item is listed")
    #expect(report.degraded.count == 1, "exactly one degraded line: \(report.degraded)")
    #expect(report.degraded.first?.channel == .commline, "it names commline")
    #expect(
      report.degraded.first?.reason == "timed out after 60s",
      "the configured 60 s limit is the one that ran out: \(report.degraded)")
    #expect(report.exitStatus == .degraded, "exit 4")
    let child =
      Int32(
        (try? String(contentsOfFile: started, encoding: .utf8))?.trimmingCharacters(
          in: .whitespacesAndNewlines) ?? "") ?? 0
    let gone = await eventually { child > 0 && kill(child, 0) != 0 && errno == ESRCH }
    #expect(gone, "the hanging program was ended with its call")
  }
}
