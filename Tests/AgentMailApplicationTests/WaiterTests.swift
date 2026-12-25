import AgentMailApplication
import AgentMailDomain
import Foundation
import Testing

private let idA = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"

private func copy(_ channel: ChannelID, _ id: String) -> ChannelCopy {
  ChannelCopy(
    channel: channel, key: ItemKey(mailID: id), reference: "r", from: "alice", fromResolved: true,
    tag: "INFO", subject: "s", receivedMs: 1, body: nil, parsed: true)
}

/// A channel whose pending list the test changes while the waiter runs.
private final class LiveChannel: Channel, @unchecked Sendable {
  let id: ChannelID
  private let lock = NSLock()
  private var items: [ChannelCopy] = []
  private var failure: (any Error)?
  init(_ id: ChannelID) { self.id = id }
  func fail(with error: (any Error)?) { lock.withLock { failure = error } }
  func put(_ item: ChannelCopy) { lock.withLock { items.append(item) } }
  func deliver(_ mail: OutgoingMail, to peer: Peer) async throws -> DeliveryResult { .delivered }
  func pending() async throws -> [ChannelCopy] {
    if let failure = lock.withLock({ failure }) { throw failure }
    return lock.withLock { items }
  }
  func readCopy(_ copy: ChannelCopy) async throws -> ChannelCopy { copy }
  func acknowledge(handled: LedgerSnapshot) async throws -> [ItemKey] { [] }
  func probe() async throws {}
}

private final class FakeSource: MailWaitSource, @unchecked Sendable {
  let channel: ChannelID = .commline
  private let lock = NSLock()
  private var waits = 0
  private var probes = 0
  private var sawCancel = false
  let waitStarted = CallLatch()
  var onWait: @Sendable (Int) async throws -> WaitResult = { _ in
    try await Task.sleep(for: .seconds(60))
    return .timedOut
  }
  var onProbe: @Sendable (Int) async throws -> Void = { _ in }

  var waitCalls: Int { lock.withLock { waits } }
  var probeCalls: Int { lock.withLock { probes } }
  var cancelled: Bool { lock.withLock { sawCancel } }

  func wait(timeout: Duration) async throws -> WaitResult {
    let call = lock.withLock { () -> Int in
      waits += 1
      return waits
    }
    waitStarted.signal()
    do {
      return try await onWait(call)
    } catch is CancellationError {
      lock.withLock { sawCancel = true }
      throw CancellationError()
    }
  }

  func probe() async throws {
    let call = lock.withLock { () -> Int in
      probes += 1
      return probes
    }
    try await onProbe(call)
  }
}

private final class FakeLease: WaiterLease, @unchecked Sendable { func release() {} }

private struct FakeLock: WaiterLock {
  let free: Bool
  func acquire() throws -> (any WaiterLease)? { free ? FakeLease() : nil }
}

private final class MemoryState: ChannelStateStore, @unchecked Sendable {
  private let lock = NSLock()
  private var table: [ChannelID: ChannelHealth] = [:]
  private var clearingFails = false
  func refuseClearing() { lock.withLock { clearingFails = true } }
  func health(of channel: ChannelID) throws -> ChannelHealth? { lock.withLock { table[channel] } }
  func set(_ health: ChannelHealth?, for channel: ChannelID) throws {
    try lock.withLock {
      if health == nil && clearingFails { throw CocoaError(.fileWriteNoPermission) }
      table[channel] = health
    }
  }
}

private final class Events: EventLog, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String] = []
  private var texts: [String] = []
  var kinds: [String] { lock.withLock { items } }
  var details: [String] { lock.withLock { texts } }
  func record(_ event: Event) {
    lock.withLock {
      items.append(event.kind)
      texts.append(event.detail)
    }
  }
}

private struct Clock0: WallClock {
  func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}
private struct NoOutbox: Outbox {
  func save(_ record: OutboxRecord) throws {}
  func load(mailID: String) throws -> OutboxRecord? { nil }
}
private struct NoLedger: Ledger {
  func snapshot() -> LedgerSnapshot { .empty }
  func markHandled(_ key: ItemKey) throws {}
}

private let fast = WaiterTimings(
  pollInterval: .milliseconds(50), mailWaitTimeout: .seconds(1), retryInterval: .milliseconds(20),
  unreachableLimit: .milliseconds(200), probeInterval: .milliseconds(100),
  spinGuard: .milliseconds(300))

private struct Rig {
  let file = LiveChannel(.file)
  let commline = LiveChannel(.commline)
  let source = FakeSource()
  let state = MemoryState()
  let events = Events()
  let clock = ManualWaiterTimekeeper()
  var lockFree = true

  func waiter(withSource: Bool = true) -> Waiter {
    let set = ChannelSet(
      channels: [file, commline], peers: [], outbox: NoOutbox(), ledger: NoLedger(), events: events,
      clock: Clock0(), timeout: .seconds(2), family: nil
    )
    return Waiter(
      set: set, source: withSource ? source : nil, lock: FakeLock(free: lockFree), state: state,
      events: events, clock: Clock0(), timings: fast, timekeeper: clock)
  }
}

/// The time of the waiter is the manual timekeeper's, so nothing here measures real time. The time
/// limit only stops a hang.
@Suite(.timeLimit(.minutes(10))) struct WaiterTests {
  @Test func mailAlreadyPendingWakesAtOnceWithoutStartingAChild() async throws {
    let rig = Rig()
    rig.file.put(copy(.file, idA))
    let outcome = try await rig.waiter().run()
    guard case .mail(let item) = outcome else {
      Issue.record("expected mail, got \(outcome)")
      return
    }
    #expect(item.key.value == idA, "the pending item is returned")
    #expect(rig.source.waitCalls == 0, "no child was started")
  }

  @Test func fileMailWakesWhileTheCommlineChildIsStillWaitingAndTheChildIsStopped() async throws {
    let rig = Rig()
    let waiter = rig.waiter()
    let run = Task { try await waiter.run() }
    await rig.source.waitStarted.untilCalled()
    await rig.clock.untilSleeping(for: fast.pollInterval)
    rig.file.put(copy(.file, idA))
    rig.clock.advance(by: fast.pollInterval)
    let outcome = try await run.value
    #expect(outcome.exitStatus == .ok, "file mail woke the waiter although the child was parked")
    #expect(rig.source.cancelled, "the parked child was cancelled on exit")
  }

  @Test func commlineMailWakesTheWaiter() async throws {
    let rig = Rig()
    let commline = rig.commline
    rig.source.onWait = { _ in
      commline.put(copy(.commline, idA))
      return .mail
    }
    let outcome = try await rig.waiter().run()
    guard case .mail(let item) = outcome else {
      Issue.record("expected mail, got \(outcome)")
      return
    }
    #expect(item.channels == [.commline], "the commline copy woke it")
  }

  @Test func aTerminalChildFailureWakesOnceAndMarksTheChannel() async throws {
    let rig = Rig()
    rig.source.onWait = { _ in throw WaitFailure.terminal("authentication refused (exit 4)") }
    let outcome = try await rig.waiter().run()
    #expect(
      outcome == .channelFailure(.commline, "authentication refused (exit 4)"),
      "the failure is the wake")
    #expect(outcome.exitStatus == .channelFailure, "exit 5")
    let health = try rig.state.health(of: .commline)
    #expect(health?.wakeReported == true, "the wake is recorded so the next waiter stays quiet")
    #expect(rig.events.kinds.contains("wake_channel_failure"), "the event is written")
  }

  @Test func theNextWaiterDoesNotStartAChildWhileTheFailureIsStillThere() async throws {
    let rig = Rig()
    try rig.state.set(
      ChannelHealth(degradedSinceMs: 1, wakeReported: true, lastProbeMs: nil, reason: "refused"),
      for: .commline)
    rig.source.onProbe = { _ in throw WaitFailure.terminal("still refused") }
    let waiter = rig.waiter()
    let run = Task { try await waiter.run() }
    let source = rig.source
    let probed = await rig.clock.elapse(step: .milliseconds(50)) { source.probeCalls >= 2 }
    #expect(probed, "it probes on its own interval")
    run.cancel()
    _ = try? await run.value
    #expect(rig.source.waitCalls == 0, "no child while the channel is marked")
  }

  @Test func aMarkThatCannotBeClearedIsNotBlamedOnTheProbe() async throws {
    let rig = Rig()
    try rig.state.set(
      ChannelHealth(degradedSinceMs: 1, wakeReported: true, lastProbeMs: nil, reason: "refused"),
      for: .commline)
    rig.state.refuseClearing()
    let waiter = rig.waiter()
    let run = Task { try await waiter.run() }
    let source = rig.source
    let probed = await rig.clock.elapse(step: .milliseconds(50)) { source.probeCalls >= 2 }
    #expect(probed, "the probe answers")
    run.cancel()
    _ = try? await run.value
    let health = try rig.state.health(of: .commline)
    #expect(health?.reason == "refused", "the probe did not fail: \(health?.reason ?? "no mark")")
    #expect(
      rig.events.details.contains { $0.hasPrefix("channel state not saved") },
      "the write failure is reported: \(rig.events.details)")
  }

  @Test func theWaiterRecoversWhenTheProbeSucceeds() async throws {
    let rig = Rig()
    try rig.state.set(
      ChannelHealth(degradedSinceMs: 1, wakeReported: true, lastProbeMs: nil, reason: "refused"),
      for: .commline)
    let commline = rig.commline
    rig.source.onWait = { _ in
      commline.put(copy(.commline, idA))
      return .mail
    }
    let outcome = try await rig.waiter().run()
    #expect(outcome.exitStatus == .ok, "the child ran again and mail woke the waiter")
    #expect(try rig.state.health(of: .commline) == nil, "the mark was cleared by the good probe")
  }

  @Test func anUnreachableServiceIsRetriedAndWakesOnlyAfterTheLimit() async throws {
    let rig = Rig()
    rig.source.onWait = { _ in throw WaitFailure.unreachable("service unreachable (exit 3)") }
    let waiter = rig.waiter()
    let run = Task { try await waiter.run() }
    // The clock moves only while the waiter rests between two tries, so a slow child costs no try.
    let tries = Int(fast.unreachableLimit / fast.retryInterval)
    for _ in 0..<tries {
      await rig.clock.untilSleeping(for: fast.retryInterval)
      rig.clock.advance(by: fast.retryInterval)
    }
    let outcome = try await run.value
    #expect(outcome.exitStatus == .channelFailure, "after the limit it is a wake")
    #expect(rig.clock.now() >= fast.unreachableLimit, "not before the limit")
    #expect(rig.source.waitCalls == tries + 1, "one try each interval: \(rig.source.waitCalls)")
  }

  @Test func aServiceThatComesBackBeforeTheLimitCausesNoWake() async throws {
    let rig = Rig()
    let commline = rig.commline
    rig.source.onWait = { call in
      if call < 3 { throw WaitFailure.unreachable("service unreachable (exit 3)") }
      commline.put(copy(.commline, idA))
      return .mail
    }
    let waiter = rig.waiter()
    let run = Task { try await waiter.run() }
    for _ in 0..<2 {
      await rig.clock.untilSleeping(for: fast.retryInterval)
      rig.clock.advance(by: fast.retryInterval)
    }
    let outcome = try await run.value
    #expect(outcome.exitStatus == .ok, "mail after the restart")
    #expect(try rig.state.health(of: .commline) == nil, "nothing was marked")
  }

  @Test func aSecondWaiterExitsWithSix() async throws {
    var rig = Rig()
    rig.lockFree = false
    let outcome = try await rig.waiter().run()
    #expect(outcome == .alreadyWaiting, "the lock is held")
    #expect(outcome.exitStatus == .alreadyWaiting, "exit 6")
    #expect(rig.source.waitCalls == 0, "nothing was started")
  }

  @Test func aWakeWithNothingToShowDoesNotSpin() async throws {
    let rig = Rig()
    rig.source.onWait = { _ in .mail }
    let waiter = rig.waiter()
    let run = Task { try await waiter.run() }
    await rig.clock.untilSleeping(for: fast.spinGuard)
    #expect(rig.source.waitCalls == 1, "the spin guard holds the loop: \(rig.source.waitCalls)")
    rig.clock.advance(by: fast.spinGuard)
    await rig.clock.untilSleeping(for: fast.spinGuard)
    #expect(rig.source.waitCalls == 2, "one more child after the guard: \(rig.source.waitCalls)")
    run.cancel()
    _ = try? await run.value
  }

  @Test func withoutACommlineSourceTheFileIsStillWatched() async throws {
    let rig = Rig()
    let waiter = rig.waiter(withSource: false)
    let run = Task { try await waiter.run() }
    await rig.clock.untilSleeping(for: fast.pollInterval)
    rig.file.put(copy(.file, idA))
    rig.clock.advance(by: fast.pollInterval)
    #expect(try await run.value.exitStatus == .ok, "file mail woke it")
  }

  @Test func cancellingTheWaiterStopsTheChild() async throws {
    let rig = Rig()
    let waiter = rig.waiter()
    let run = Task { try await waiter.run() }
    await rig.source.waitStarted.untilCalled()
    run.cancel()
    _ = try? await run.value
    #expect(rig.source.cancelled, "the child saw the cancel")
  }

  @Test func aChannelThatKeepsFailingWakesTheWaiterEvenWithoutACommlineChild() async throws {
    let rig = Rig()
    rig.file.fail(with: ChannelError.unavailable("mailbox unreadable"))
    let waiter = rig.waiter(withSource: false)
    let run = Task { try await waiter.run() }
    await rig.clock.elapse(fast.unreachableLimit, step: fast.pollInterval)
    let outcome = try await run.value
    guard case .channelFailure(let channel, let reason) = outcome else {
      Issue.record("expected a channel failure, got \(outcome)")
      return
    }
    #expect(channel == .file, "the failing channel is named")
    #expect(reason.contains("mailbox unreadable"), "the reason is passed on: \(reason)")
    #expect(try rig.state.health(of: .file)?.wakeReported == true, "the wake is recorded once")
  }

  @Test func theNextWaiterStaysQuietWhileADegradedChannelIsAlreadyReported() async throws {
    let rig = Rig()
    rig.file.fail(with: ChannelError.unavailable("mailbox unreadable"))
    try rig.state.set(
      ChannelHealth(degradedSinceMs: 1, wakeReported: true, lastProbeMs: nil, reason: "x"),
      for: .file)
    let waiter = rig.waiter(withSource: false)
    let run = Task { try await waiter.run() }
    await rig.clock.elapse(.milliseconds(700), step: .milliseconds(50))
    run.cancel()
    do {
      let outcome = try await run.value
      Issue.record("the waiter ended with \(outcome) although the failure was reported")
    } catch is CancellationError {
    }
  }

  @Test func aRecoveredChannelDropsItsMarkSoTheNextFailureWakesAgain() async throws {
    let rig = Rig()
    try rig.state.set(
      ChannelHealth(degradedSinceMs: 1, wakeReported: true, lastProbeMs: nil, reason: "x"),
      for: .file)
    let waiter = rig.waiter(withSource: false)
    let run = Task { try await waiter.run() }
    await rig.clock.untilSleeping(for: fast.pollInterval)
    rig.file.put(copy(.file, idA))
    rig.clock.advance(by: fast.pollInterval)
    _ = try await run.value
    #expect(try rig.state.health(of: .file) == nil, "a healthy answer clears the old mark")
  }
}
