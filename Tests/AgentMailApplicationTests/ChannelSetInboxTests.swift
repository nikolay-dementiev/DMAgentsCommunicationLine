import AgentMailApplication
import AgentMailDomain
import Foundation
import Testing

private let idA = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
private let idB = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"

private func copy(_ channel: ChannelID, _ id: String, ms: Int, body: String? = nil) -> ChannelCopy {
  ChannelCopy(
    channel: channel, key: ItemKey(mailID: id), reference: "\(channel.rawValue)-\(id.prefix(1))",
    from: "alice", fromResolved: true, tag: "INFO", subject: "subject \(id.prefix(1))",
    receivedMs: ms, body: body, parsed: true)
}

private final class Log: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []
  func add(_ line: String) { lock.withLock { lines.append(line) } }
  var all: [String] { lock.withLock { lines } }
}

private final class InboxChannel: Channel, @unchecked Sendable {
  let id: ChannelID
  let log: Log
  var items: [ChannelCopy]
  var failure: ChannelError?
  var hangs = false
  /// Called once a call is hanging, with no other call left in progress, so a test knows when the
  /// limit may end.
  var onHang: (@Sendable () async -> Void)?
  var onPending: (@Sendable () -> Void)?
  var ackFailure: ChannelError?
  private let lock = NSLock()
  private var acked: Set<String> = []

  init(_ id: ChannelID, log: Log, items: [ChannelCopy]) {
    self.id = id
    self.log = log
    self.items = items
  }

  func deliver(_ mail: OutgoingMail, to peer: Peer) async throws -> DeliveryResult { .delivered }

  func pending() async throws -> [ChannelCopy] {
    if hangs {
      await onHang?()
      try await Task.sleep(for: .seconds(3600))
    }
    if let failure { throw failure }
    defer { onPending?() }
    return lock.withLock { items.filter { !acked.contains($0.key.value) } }
  }

  func readCopy(_ copy: ChannelCopy) async throws -> ChannelCopy {
    if let failure { throw failure }
    return ChannelCopy(
      channel: copy.channel, key: copy.key, reference: copy.reference, from: copy.from,
      fromResolved: copy.fromResolved, tag: copy.tag, subject: copy.subject,
      receivedMs: copy.receivedMs, body: "body of \(id.rawValue)", parsed: true)
  }

  func acknowledge(handled: LedgerSnapshot) async throws -> [ItemKey] {
    if let ackFailure { throw ackFailure }
    if let failure { throw failure }
    let keys = lock.withLock { items.map(\.key).filter { handled.contains($0) } }
    lock.withLock { acked.formUnion(keys.map(\.value)) }
    for key in keys { log.add("ack \(id.rawValue) \(key.value.prefix(1))") }
    return keys
  }

  func probe() async throws {}
}

private final class MemoryLedger: Ledger, @unchecked Sendable {
  private let lock = NSLock()
  private var keys: Set<String> = []
  var unreadable: String?
  var failOnWrite = false
  let log: Log
  init(log: Log) { self.log = log }
  func snapshot() -> LedgerSnapshot {
    lock.withLock { LedgerSnapshot(handled: keys, unreadableReason: unreadable) }
  }
  func markHandled(_ key: ItemKey) throws {
    if failOnWrite { throw ChannelError.unavailable("read-only") }
    lock.withLock { _ = keys.insert(key.ledgerValue) }
    log.add("ledger \(key.value.prefix(1))")
  }
}

private struct NoOutbox: Outbox {
  func save(_ record: OutboxRecord) throws {}
  func load(mailID: String) throws -> OutboxRecord? { nil }
}

private final class Events: EventLog, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String] = []
  var kinds: [String] { lock.withLock { items } }
  func record(_ event: Event) { lock.withLock { items.append(event.kind) } }
}

private struct Clock0: WallClock { func nowMs() -> Int64 { 0 } }

private struct Fixture {
  let log = Log()
  let file: InboxChannel
  let commline: InboxChannel
  let ledger: MemoryLedger
  let events = Events()
  let set: ChannelSet

  init(
    file fileItems: [ChannelCopy], commline commlineItems: [ChannelCopy],
    timeout: Duration = .seconds(600),
    timer: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    let log = log
    file = InboxChannel(.file, log: log, items: fileItems)
    commline = InboxChannel(.commline, log: log, items: commlineItems)
    ledger = MemoryLedger(log: log)
    set = ChannelSet(
      channels: [file, commline], peers: [], outbox: NoOutbox(), ledger: ledger, events: events,
      clock: Clock0(), timeout: timeout, family: nil, timer: timer)
  }
}

@Suite(.timeLimit(.minutes(10))) struct ChannelSetInboxTests {
  @Test func aMailIDOnBothChannelsIsOneItemAndTheListFollowsTheFile() async throws {
    let f = Fixture(
      file: [copy(.file, idB, ms: 200), copy(.file, idA, ms: 100)],
      commline: [copy(.commline, idB, ms: 205)])
    let report = try await f.set.inbox()
    #expect(report.items.map(\.key.value) == [idB, idA], "the order of the file")
    #expect(report.items.first?.channels == [.file, .commline], "both copies merged into one item")
    #expect(report.exitStatus == .ok, "nothing degraded")
  }

  @Test func handledItemsAreNotShownAgain() async throws {
    let f = Fixture(file: [copy(.file, idA, ms: 1)], commline: [copy(.commline, idB, ms: 2)])
    try f.ledger.markHandled(ItemKey(mailID: idA))
    let report = try await f.set.inbox()
    #expect(report.items.map(\.key.value) == [idB], "the handled Mail-Id is subtracted")
  }

  @Test func aHandledItemStaysHiddenEvenWhenItsCopyCannotBeAcknowledgedYet() async throws {
    let f = Fixture(file: [copy(.file, idA, ms: 1)], commline: [copy(.commline, idA, ms: 2)])
    f.commline.ackFailure = .unavailable("unreachable (exit 3)")
    try f.ledger.markHandled(ItemKey(mailID: idA))
    let report = try await f.set.inbox()
    #expect(report.items.isEmpty, "the ledger decides what is shown, not the channel state")
  }

  @Test func aDownChannelDegradesTheListButTheOtherChannelStillAnswers() async throws {
    let f = Fixture(file: [copy(.file, idA, ms: 1)], commline: [])
    f.commline.failure = .unavailable("unreachable (exit 3)")
    let report = try await f.set.inbox()
    #expect(report.items.count == 1, "the file item is shown")
    #expect(
      report.degraded == [Degradation(channel: .commline, reason: "unreachable (exit 3)")],
      "the reason is reported")
    #expect(report.exitStatus == .degraded, "exit 4")
  }

  @Test func aHangingChannelTimesOut() async throws {
    let keeper = ManualWaiterTimekeeper()
    let fileAnswered = CallLatch()
    let hung = CallLatch()
    let f = Fixture(
      file: [copy(.file, idA, ms: 1)], commline: [], timeout: .seconds(60),
      timer: keeper.sleep(for:))
    f.file.onPending = { fileAnswered.signal() }
    f.commline.hangs = true
    f.commline.onHang = {
      // Each call has its own limit: the hanging call is the only one left when only one is timed.
      await keeper.untilSleepsBegun(2)
      await fileAnswered.untilCalled()
      await keeper.untilSleepers { $0 == 1 }
      hung.signal()
    }
    let listing = Task { try await f.set.inbox() }
    await hung.untilCalled()
    keeper.advance(by: .seconds(60))
    let report = try await listing.value
    #expect(report.items.count == 1, "the answer did not wait for the hang")
    #expect(report.degraded.first?.reason.hasPrefix("timed out") == true, "timeout is the reason")
  }

  @Test func noChannelAnsweringIsAFailureNotAnEmptyInbox() async throws {
    let f = Fixture(file: [], commline: [])
    f.file.failure = .unavailable("no mailbox")
    f.commline.failure = .unavailable("down")
    let report = try await f.set.inbox()
    #expect(report.unreachable, "nothing could be read")
    #expect(report.exitStatus == .failed, "exit 1")
  }

  @Test func anUnreadableLedgerShowsEverythingAndSaysSo() async throws {
    let f = Fixture(file: [copy(.file, idA, ms: 1)], commline: [])
    f.ledger.unreadable = "ledger unreadable: permission denied"
    let report = try await f.set.inbox()
    #expect(report.items.count == 1, "fails toward showing mail")
    #expect(
      report.degraded.contains(
        Degradation(channel: nil, reason: "ledger unreadable: permission denied")),
      "the ledger is named")
  }

  @Test func readReturnsTheBodyOfEveryCopy() async throws {
    let f = Fixture(file: [copy(.file, idA, ms: 1)], commline: [copy(.commline, idA, ms: 2)])
    let report = try await f.set.read(idA)
    #expect(
      report.item.copies.map(\.body) == ["body of file", "body of commline"], "both bodies read")
    #expect(report.exitStatus == .ok, "nothing degraded")
  }

  @Test func readOfAnUnknownKeyIsRefused() async throws {
    let f = Fixture(file: [], commline: [])
    await #expect(throws: ItemError.unknownKey(idA)) { _ = try await f.set.read(idA) }
  }

  @Test func ackWritesTheLedgerBeforeAnyChannelCopy() async throws {
    let f = Fixture(file: [copy(.file, idA, ms: 1)], commline: [copy(.commline, idA, ms: 2)])
    let report = try await f.set.acknowledge(idA)
    #expect(f.log.all.first == "ledger a", "the ledger comes first: \(f.log.all)")
    #expect(Set(f.log.all.dropFirst()) == ["ack file a", "ack commline a"], "then both copies")
    #expect(report.exitStatus == .ok, "fully acknowledged")
  }

  @Test func ackWhileACommlineIsDownIsPartialAndALaterCallFinishesIt() async throws {
    let f = Fixture(file: [copy(.file, idA, ms: 1)], commline: [copy(.commline, idA, ms: 2)])
    f.commline.ackFailure = .unavailable("unreachable (exit 3)")
    let report = try await f.set.acknowledge(idA)
    #expect(report.exitStatus == .partial, "exit 3")
    #expect(f.events.kinds.contains("ack_copy_failed"), "the failed copy is an event")
    f.commline.ackFailure = nil
    let next = try await f.set.inbox()
    #expect(next.items.isEmpty, "the handled item is not shown again")
    #expect(f.log.all.contains("ack commline a"), "the inbox call acknowledged the leftover copy")
  }

  @Test func theAckReportNamesTheAcknowledgedChannelsAndWhetherTheLedgerKnewTheKey() async throws {
    let f = Fixture(file: [copy(.file, idA, ms: 1)], commline: [copy(.commline, idA, ms: 2)])
    f.commline.ackFailure = .unavailable("down")
    let first = try await f.set.acknowledge(idA)
    #expect(first.acknowledged == [.file], "only the file copy is acknowledged")
    #expect(!first.alreadyHandled, "the first ack records the key")
    f.commline.ackFailure = nil
    let second = try await f.set.acknowledge(idA)
    #expect(second.alreadyHandled, "the ledger knew the key the second time")
    #expect(second.acknowledged == [.file, .commline], "both copies are acknowledged by now")
  }

  @Test func ackOfAnUnknownKeyTouchesNothing() async throws {
    let f = Fixture(file: [copy(.file, idA, ms: 1)], commline: [])
    await #expect(throws: ItemError.unknownKey(idB)) { _ = try await f.set.acknowledge(idB) }
    #expect(f.log.all.isEmpty, "no ledger line and no channel call")
  }

  @Test func aLedgerThatCannotBeWrittenStopsTheAck() async throws {
    let f = Fixture(file: [copy(.file, idA, ms: 1)], commline: [])
    f.ledger.failOnWrite = true
    await #expect(throws: ItemError.self) { _ = try await f.set.acknowledge(idA) }
    #expect(f.log.all.isEmpty, "no copy was acknowledged without the ledger line")
  }
}
