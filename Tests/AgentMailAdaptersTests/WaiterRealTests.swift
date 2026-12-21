import AgentMailCommlineChannel
import AgentMailFileChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

private struct Clock1: WallClock {
  func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}

private final class Events: EventLog, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String] = []
  var kinds: [String] { lock.withLock { items } }
  func record(_ event: Event) { lock.withLock { items.append(event.kind) } }
}

private let timings = WaiterTimings(
  pollInterval: .milliseconds(200), mailWaitTimeout: .seconds(2),
  retryInterval: .milliseconds(100), unreachableLimit: .seconds(1),
  probeInterval: .milliseconds(300), spinGuard: .milliseconds(300))

private final class Flag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false
  func set() { lock.withLock { value = true } }
  var isSet: Bool { lock.withLock { value } }
}

private struct World {
  let folder = TemporaryFolder()
  let service: CommlineTestService
  let alice: CommlineTestService.Agent
  let bob: CommlineTestService.Agent
  let events = Events()
  /// bob's token as the waiter sees it: a copy the test can break and repair.
  let bobToken: String

  init() async throws {
    service = try await CommlineTestService.start()
    alice = try await service.addAgent(family: "fam", name: "alice")
    bob = try await service.addAgent(family: "fam", name: "bob")
    bobToken = folder.file("bob.token")
    folder.write("box/MAILBOX.md", "")  // creating a mailbox is a setup step, not the facade's
    try breakToken()
  }

  func breakToken() throws {
    folder.write("bob.token", "not-a-real-token\n", mode: 0o600)
  }

  func repairToken() throws {
    let real = try String(contentsOfFile: bob.tokenFile, encoding: .utf8)
    folder.write("bob.token", real, mode: 0o600)
  }

  func commline() -> CommlineChannel {
    CommlineChannel(
      config: AgentSettings.CommlineChannel(
        binary: service.commlineBinary, store: service.store, principalID: bob.principalID,
        tokenFile: bobToken),
      peers: [], runner: FoundationProcessRunner(), timeout: .seconds(hangGuard))
  }

  func waiter() -> Waiter {
    let commline = commline()
    let file = FileMailboxChannel(
      config: fileConfig(folder, role: "BETA"), peers: [], timeZone: utc, now: { fixedNow },
      writer: SingleWriteEntryWriter(), lockTimeout: hangGuard)
    let set = ChannelSet(
      channels: [file, commline], peers: [],
      outbox: JSONOutbox(directory: folder.file("o")),
      ledger: JSONLLedger(path: folder.file("l.jsonl"), lockPath: folder.file("l.lock")),
      events: events, clock: Clock1(), timeout: .seconds(hangGuard), family: nil
    )
    return Waiter(
      set: set, source: commline, lock: FlockWaiterLock(path: folder.file("waiter.lock")),
      state: JSONChannelStateStore(path: folder.file("channel-state.json")), events: events,
      clock: Clock1(), timings: timings)
  }

  func sendToBob() async throws {
    let sender = CommlineChannel(
      config: AgentSettings.CommlineChannel(
        binary: service.commlineBinary, store: service.store, principalID: alice.principalID,
        tokenFile: alice.tokenFile),
      peers: [], runner: FoundationProcessRunner(), timeout: .seconds(hangGuard))
    let peer = Peer(name: "bob", role: nil, principalID: bob.principalID, mode: .commline)
    _ = try await sender.deliver(
      OutgoingMail(
        mailID: UUID().uuidString.lowercased(), tag: "T", subject: "s", body: "b", route: .commline),
      to: peer)
  }
}

@Suite(.timeLimit(.minutes(10))) struct WaiterRealTests {
  @Test func aRefusedTokenWakesOnceTheNextWaiterStaysQuietAndRepairRecovers() async throws {
    let world = try await World()

    let first = try await world.waiter().run()
    #expect(first.exitStatus == .channelFailure, "the refusal is the one wake (exit 5)")
    #expect(world.events.kinds.contains("wake_channel_failure"), "recorded as an event")

    let finished = Flag()
    let second = Task {
      defer { finished.set() }
      return try await world.waiter().run()
    }
    try await Task.sleep(for: .milliseconds(500))
    #expect(!finished.isSet, "the next waiter did not wake again for the same failure")
    #expect(try await world.service.waitProcessCount() == 0, "the next waiter started no child")
    second.cancel()
    _ = try? await second.value

    try world.repairToken()
    let third = Task { try await world.waiter().run() }
    let parked = try await eventually { try await world.service.waitProcessCount() == 1 }
    #expect(parked, "the repaired waiter parked a `commline wait`")
    try await world.sendToBob()
    let outcome = try await third.value
    #expect(outcome.exitStatus == .ok, "after the repair, mail wakes the waiter")
    let state = JSONChannelStateStore(path: world.folder.file("channel-state.json"))
    #expect(try state.health(of: .commline) == nil, "the mark was cleared")
  }

  @Test func stoppingTheWaiterLeavesNoWaitChildBehind() async throws {
    let world = try await World()
    try world.repairToken()
    let run = Task { try await world.waiter().run() }
    let parked = try await eventually { try await world.service.waitProcessCount() == 1 }
    #expect(parked, "one parked `commline wait`")
    run.cancel()
    _ = try? await run.value
    let gone = try await eventually { try await world.service.waitProcessCount() == 0 }
    #expect(gone, "no leaked child after the waiter stopped")
  }

  @Test func aSecondWaiterIsRefusedWhileTheFirstRuns() async throws {
    let world = try await World()
    try world.repairToken()
    let first = Task { try await world.waiter().run() }
    let lock = FlockWaiterLock(path: world.folder.file("waiter.lock"))
    let held = try await eventually { try lock.isHeld() }
    #expect(held, "the first waiter holds the lock")
    let second = try await world.waiter().run()
    #expect(second.exitStatus == .alreadyWaiting, "exit 6")
    #expect(
      try FlockWaiterLock(path: world.folder.file("waiter.lock")).isHeld(),
      "wait --running would say yes")
    first.cancel()
    _ = try? await first.value
  }
}
