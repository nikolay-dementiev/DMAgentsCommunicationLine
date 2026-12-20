import AgentMailApplication
import AgentMailDomain
import Foundation
import Testing

private let mailID = "11111111-1111-4111-8111-111111111111"

private final class Recorder: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []
  func add(_ line: String) { lock.withLock { lines.append(line) } }
  var all: [String] { lock.withLock { lines } }
}

private final class FakeChannel: Channel, @unchecked Sendable {
  let id: ChannelID
  private let recorder: Recorder
  private let behaviour: @Sendable (Int) async throws -> DeliveryResult
  private let lock = NSLock()
  private var calls = 0
  var deliverCount: Int { lock.withLock { calls } }
  private var principals: [String] = []
  /// The principal id of every peer a copy was handed to, in order.
  var deliveredTo: [String] { lock.withLock { principals } }

  init(
    _ id: ChannelID, recorder: Recorder,
    behaviour: @escaping @Sendable (Int) async throws -> DeliveryResult = { _ in .delivered }
  ) {
    self.id = id
    self.recorder = recorder
    self.behaviour = behaviour
  }

  func deliver(_ mail: OutgoingMail, to peer: Peer) async throws -> DeliveryResult {
    let call = lock.withLock { () -> Int in
      calls += 1
      principals.append(peer.principalID ?? "")
      return calls
    }
    recorder.add("deliver \(id.rawValue)")
    return try await behaviour(call)
  }
  func pending() async throws -> [ChannelCopy] { [] }
  func readCopy(_ copy: ChannelCopy) async throws -> ChannelCopy { copy }
  func acknowledge(handled: LedgerSnapshot) async throws -> [ItemKey] { [] }
  func probe() async throws {}
}

private final class MemoryOutbox: Outbox, @unchecked Sendable {
  private let lock = NSLock()
  private var records: [String: OutboxRecord] = [:]
  private var saved: [OutboxRecord] = []
  var failOnSave = false
  var failFromSave: Int?
  var history: [OutboxRecord] { lock.withLock { saved } }
  func save(_ record: OutboxRecord) throws {
    if failOnSave { throw ChannelError.unavailable("disk full") }
    if let failFromSave, lock.withLock({ saved.count }) >= failFromSave {
      throw ChannelError.unavailable("disk full")
    }
    lock.withLock {
      records[record.mailID] = record
      saved.append(record)
    }
  }
  func load(mailID: String) throws -> OutboxRecord? { lock.withLock { records[mailID] } }
}

private final class MemoryEvents: EventLog, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [Event] = []
  var kinds: [String] { lock.withLock { items.map(\.kind) } }
  func record(_ event: Event) { lock.withLock { items.append(event) } }
}

private struct EmptyLedger: Ledger {
  func snapshot() -> LedgerSnapshot { .empty }
  func markHandled(_ key: ItemKey) throws {}
}

private struct FixedClock: WallClock { func nowMs() -> Int64 { 1_000 } }

private func peer(_ mode: Mode?) -> Peer {
  Peer(name: "bob", role: "B", principalID: "pid-bob", mode: mode)
}

private func makeSet(
  mode: Mode?, channels: [FakeChannel], outbox: MemoryOutbox = MemoryOutbox(),
  events: MemoryEvents = MemoryEvents(), timeout: Duration = .seconds(600),
  routeOverride: Mode? = nil,
  timer: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
) -> ChannelSet {
  ChannelSet(
    channels: channels, peers: [peer(mode)], outbox: outbox, ledger: EmptyLedger(), events: events,
    clock: FixedClock(),
    timeout: timeout, routeOverride: routeOverride, family: nil, timer: timer)
}

private func send(_ set: ChannelSet) async throws -> SendReport {
  try await set.send(to: "bob", tag: "INFO", subject: "s", body: "b", mailID: mailID)
}

@Suite(.timeLimit(.minutes(10))) struct ChannelSetSendTests {
  @Test func aDualPeerGetsFileThenCommlineAndTheOutboxIsWrittenFirst() async throws {
    let recorder = Recorder()
    let outbox = MemoryOutbox()
    let file = FakeChannel(.file, recorder: recorder) { _ in
      recorder.add("outbox has \(outbox.history.count) record(s)")
      return .delivered
    }
    let commline = FakeChannel(.commline, recorder: recorder)
    let report = try await send(makeSet(mode: .dual, channels: [commline, file], outbox: outbox))
    #expect(
      recorder.all == ["deliver file", "outbox has 1 record(s)", "deliver commline"],
      "file first, outbox saved before the first channel: \(recorder.all)")
    #expect(report.exitStatus == .ok, "both route channels delivered")
    #expect(report.results.map(\.channel) == [.file, .commline], "one result per channel in order")
    #expect(
      outbox.history.first?.results == ["file": .pending, "commline": .pending],
      "the first saved record is all pending")
    #expect(
      outbox.history.last?.results == ["file": .delivered, "commline": .delivered],
      "the last saved record is all delivered")
  }

  @Test func aFilePeerNeverTouchesCommline() async throws {
    let recorder = Recorder()
    let commline = FakeChannel(.commline, recorder: recorder)
    let report = try await send(
      makeSet(mode: .file, channels: [FakeChannel(.file, recorder: recorder), commline]))
    #expect(commline.deliverCount == 0, "commline untouched for a file peer")
    #expect(report.exitStatus == .ok, "delivered on file")
  }

  @Test func aFailedCommlineOfADualPeerIsPartialAndRecorded() async throws {
    let recorder = Recorder()
    let events = MemoryEvents()
    let outbox = MemoryOutbox()
    let set = makeSet(
      mode: .dual,
      channels: [
        FakeChannel(.file, recorder: recorder),
        FakeChannel(.commline, recorder: recorder) { _ in throw ChannelError.unavailable("down") },
      ], outbox: outbox, events: events)
    let report = try await send(set)
    #expect(report.exitStatus == .partial, "one of two route channels delivered")
    #expect(report.results.last?.outcome == .failed("down"), "the reason is reported")
    #expect(events.kinds.contains("partial_delivery"), "the partial delivery is an event")
    #expect(outbox.history.last?.results["commline"] == .failed, "the outbox remembers the failure")
  }

  @Test func aRefusedChannelIsNotRecordedAsAFailover() async throws {
    let recorder = Recorder()
    let events = MemoryEvents()
    let set = makeSet(
      mode: .commline,
      channels: [
        FakeChannel(.file, recorder: recorder) { _ in throw ChannelError.unavailable("full") },
        FakeChannel(.commline, recorder: recorder) { _ in throw ChannelError.unavailable("down") },
      ], events: events)
    _ = try await set.send(
      to: "bob", tag: "INFO", subject: "s", body: "b", mailID: mailID)
    let before = events.kinds.filter { $0 == "failover" }.count

    _ = try await set.resend(mailID: mailID, refused: [.file: "stale"])

    #expect(events.kinds.filter { $0 == "failover" }.count == before, "nothing was written")
  }

  @Test func aCommlinePeerFailsOverToFileWhenCommlineIsDown() async throws {
    let recorder = Recorder()
    let events = MemoryEvents()
    let set = makeSet(
      mode: .commline,
      channels: [
        FakeChannel(.file, recorder: recorder),
        FakeChannel(.commline, recorder: recorder) { _ in throw ChannelError.unavailable("down") },
      ], events: events)
    let report = try await send(set)
    #expect(report.exitStatus == .partial, "delivered only by failover is exit 3")
    #expect(
      report.results.map(\.role) == [.route, .failover], "commline was the route, file the failover"
    )
    #expect(report.results.last?.outcome == .delivered, "the failover copy landed")
    #expect(events.kinds.contains("failover"), "the failover is an event")
  }

  @Test func nothingDeliveredIsAFailure() async throws {
    let recorder = Recorder()
    let down = FakeChannel(.file, recorder: recorder) { _ in throw ChannelError.unavailable("down")
    }
    let report = try await send(makeSet(mode: .file, channels: [down]))
    #expect(report.exitStatus == .failed, "no channel delivered")
  }

  @Test func resendRetriesOnlyTheChannelThatDidNotDeliver() async throws {
    let recorder = Recorder()
    let file = FakeChannel(.file, recorder: recorder)
    let commline = FakeChannel(.commline, recorder: recorder) { call in
      if call == 1 { throw ChannelError.unavailable("down") }
      return .delivered
    }
    let set = makeSet(mode: .dual, channels: [file, commline])
    _ = try await send(set)
    let report = try await set.resend(mailID: mailID)
    #expect(file.deliverCount == 1, "file was not written again")
    #expect(commline.deliverCount == 2, "commline was retried")
    #expect(report.exitStatus == .ok, "now delivered everywhere")
    #expect(report.results.first?.outcome == .alreadyThere, "the earlier copy is reported as there")
  }

  @Test func aHangingChannelTimesOutAndDoesNotBlockTheOther() async throws {
    let recorder = Recorder()
    // The limit is moved by the test once the call has hung, so it never depends on the speed of
    // the machine.
    let keeper = ManualWaiterTimekeeper()
    let hung = CallLatch()
    let hang = FakeChannel(.file, recorder: recorder) { _ in
      await keeper.untilSleepers { $0 >= 1 }
      hung.signal()
      try await Task.sleep(for: .seconds(3600))
      return .delivered
    }
    let commline = FakeChannel(.commline, recorder: recorder)
    let set = makeSet(
      mode: .dual, channels: [hang, commline], timeout: .seconds(60), timer: keeper.sleep(for:))
    let sending = Task { try await send(set) }
    await hung.untilCalled()
    keeper.advance(by: .seconds(60))
    let report = try await sending.value
    #expect(
      report.results.first?.outcome == .failed("timed out after 60s"), "the hang is reported")
    #expect(report.results.last?.outcome == .delivered, "the other channel still delivered")
  }

  @Test func anOutboxThatCannotBeWrittenStopsTheSendBeforeAnyChannel() async throws {
    let recorder = Recorder()
    let outbox = MemoryOutbox()
    outbox.failOnSave = true
    let file = FakeChannel(.file, recorder: recorder)
    await #expect(throws: SendError.self) {
      _ = try await send(makeSet(mode: .file, channels: [file], outbox: outbox))
    }
    #expect(file.deliverCount == 0, "nothing was written without a record")
  }

  @Test func anUnknownRecipientIsRefused() async throws {
    let set = makeSet(mode: .file, channels: [])
    await #expect(throws: SendError.unknownPeer("carol")) {
      _ = try await set.send(to: "carol", tag: "T", subject: "s", body: "b", mailID: mailID)
    }
  }

  @Test func aRouteOverrideReplacesThePeerModeSoAFallbackSendGoesToTheFileMailbox() async throws {
    let recorder = Recorder()
    let commline = FakeChannel(.commline, recorder: recorder)
    let file = FakeChannel(.file, recorder: recorder)
    let outbox = MemoryOutbox()
    let report = try await send(
      makeSet(
        mode: .commline, channels: [file, commline], outbox: outbox, routeOverride: .file))
    #expect(commline.deliverCount == 0, "commline untouched while the settings are not trusted")
    #expect(file.deliverCount == 1, "the file mailbox received it")
    #expect(report.exitStatus == .ok, "delivered")
    #expect(outbox.history.first?.route == .file, "the outbox records the route actually used")
  }

  @Test func anOutboxSaveThatFailsAfterADeliveryStillReportsTheDelivery() async throws {
    let recorder = Recorder()
    let events = MemoryEvents()
    let outbox = MemoryOutbox()
    let file = FakeChannel(.file, recorder: recorder)
    let set = makeSet(mode: .file, channels: [file], outbox: outbox, events: events)
    let initial = OutboxRecord(
      mailID: mailID, to: "bob", tag: "INFO", subject: "s", body: "b", route: .file,
      results: ["file": .pending], createdMs: 1)
    try outbox.save(initial)
    outbox.failFromSave = 1  // the post-delivery save fails
    let report = try await set.resend(mailID: mailID)
    #expect(file.deliverCount == 1, "the channel was written")
    #expect(report.exitStatus == .ok, "the mail was delivered, so the send is not a failure")
    #expect(
      events.kinds.contains("outbox_save_failed"), "the stale record is recorded: \(events.kinds)")
  }

  @Test(.timeLimit(.minutes(10))) func cancellingTheCallerIsRethrownAndDoesNotMarkTheChannelFailed()
    async throws
  {
    let recorder = Recorder()
    let outbox = MemoryOutbox()
    let sawCancel = Recorder()
    let started = Recorder()
    let hanging = FakeChannel(.file, recorder: recorder) { _ in
      started.add("started")
      do {
        try await Task.sleep(for: .seconds(3600))
      } catch {
        sawCancel.add("cancelled")
        throw error
      }
      return .delivered
    }
    let set = makeSet(mode: .file, channels: [hanging], outbox: outbox)
    let task = Task { try await send(set) }
    while started.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    task.cancel()
    await #expect(throws: CancellationError.self) { _ = try await task.value }
    // The abandoned call ends on its own task, after the caller's error.
    while sawCancel.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    #expect(sawCancel.all == ["cancelled"], "the abandoned channel call was cancelled too")
    #expect(
      outbox.history.last?.results == ["file": .pending],
      "an interrupted attempt stays pending so resend repeats it: \(String(describing: outbox.history.last))"
    )
  }
}

private func twoBobs(channel: FakeChannel, outbox: MemoryOutbox = MemoryOutbox()) -> ChannelSet {
  ChannelSet(
    channels: [channel],
    peers: [
      Peer(name: "bob", role: nil, principalID: "pid-bob-fam", mode: .commline, family: "fam"),
      Peer(name: "bob", role: nil, principalID: "pid-bob-other", mode: .commline, family: "other"),
    ], outbox: outbox, ledger: EmptyLedger(), events: MemoryEvents(), clock: FixedClock(),
    timeout: .seconds(600), routeOverride: nil, family: "fam")
}

@Suite(.timeLimit(.minutes(10))) struct ChannelSetPeerChoiceTests {
  @Test func aQualifiedNameIsDeliveredToThatPeerByItsPrincipalId() async throws {
    let channel = FakeChannel(.commline, recorder: Recorder())
    _ = try await twoBobs(channel: channel).send(
      to: "other/bob", tag: "T", subject: "s", body: "b", mailID: mailID)
    #expect(channel.deliveredTo == ["pid-bob-other"], "the peer of family other, not the first bob")
  }

  @Test func aBareNameOfTwoFamiliesIsRefusedBeforeAnythingIsSaved() async throws {
    let channel = FakeChannel(.commline, recorder: Recorder())
    let outbox = MemoryOutbox()
    await #expect(throws: SendError.ambiguousPeer("bob", ["fam/bob", "other/bob"])) {
      _ = try await twoBobs(channel: channel, outbox: outbox).send(
        to: "bob", tag: "T", subject: "s", body: "b", mailID: mailID)
    }
    #expect(outbox.history.isEmpty, "no outbox record for a mail that has no recipient")
    #expect(channel.deliverCount == 0, "and no copy")
  }

  @Test func aResendFindsTheSamePeerAgain() async throws {
    let channel = FakeChannel(.commline, recorder: Recorder()) { call in
      if call == 1 { throw ChannelError.unavailable("down") }
      return .delivered
    }
    let outbox = MemoryOutbox()
    let set = twoBobs(channel: channel, outbox: outbox)
    _ = try await set.send(to: "other/bob", tag: "T", subject: "s", body: "b", mailID: mailID)
    _ = try await set.resend(mailID: mailID)
    #expect(
      channel.deliveredTo == ["pid-bob-other", "pid-bob-other"],
      "the second attempt goes to the same peer of another family")
  }
}

private func foreignSet(
  file: FakeChannel, commline: FakeChannel, override: Mode? = nil,
  outbox: MemoryOutbox = MemoryOutbox()
) -> ChannelSet {
  ChannelSet(
    channels: [file, commline],
    peers: [
      Peer(name: "carol", role: "BETA", principalID: "pid-carol", mode: .dual, family: "other")
    ], outbox: outbox, ledger: EmptyLedger(), events: MemoryEvents(), clock: FixedClock(),
    timeout: .seconds(600), routeOverride: override, family: "fam")
}

@Suite(.timeLimit(.minutes(10))) struct ChannelSetForeignPeerTests {
  @Test func aPeerOfAnotherFamilyIsNeverWrittenToTheFileWhateverItsModeOrTheOverride() async throws
  {
    for override in [nil, Mode.file, Mode.dual] {
      let file = FakeChannel(.file, recorder: Recorder())
      let commline = FakeChannel(.commline, recorder: Recorder())
      let outbox = MemoryOutbox()
      _ = try await foreignSet(file: file, commline: commline, override: override, outbox: outbox)
        .send(to: "carol", tag: "T", subject: "s", body: "b", mailID: mailID)
      #expect(
        outbox.history.map(\.route) == Array(repeating: .commline, count: outbox.history.count),
        "the stored route says commline with override \(String(describing: override))")
      #expect(!outbox.history.isEmpty, "the record was stored")
      #expect(file.deliverCount == 0, "no file copy with override \(String(describing: override))")
      #expect(
        commline.deliverCount == 1,
        "one commline copy with override \(String(describing: override))")
    }
  }

  @Test func whenCommlineRefusesThereIsNoFailoverToTheFile() async throws {
    let file = FakeChannel(.file, recorder: Recorder())
    let commline = FakeChannel(.commline, recorder: Recorder()) { _ in
      throw ChannelError.refused("no rule")
    }
    let report = try await foreignSet(file: file, commline: commline).send(
      to: "carol", tag: "T", subject: "s", body: "b", mailID: mailID)
    #expect(file.deliverCount == 0, "nothing is written to the own mailbox")
    #expect(report.exitStatus != .ok, "the refusal is the result")
  }

  @Test func aResendAfterARefusalStaysOffTheFileToo() async throws {
    let file = FakeChannel(.file, recorder: Recorder())
    let commline = FakeChannel(.commline, recorder: Recorder()) { _ in
      throw ChannelError.refused("no rule")
    }
    let set = foreignSet(file: file, commline: commline)
    _ = try await set.send(to: "carol", tag: "T", subject: "s", body: "b", mailID: mailID)
    _ = try await set.resend(mailID: mailID)
    #expect(file.deliverCount == 0, "still nothing in the own mailbox")
    #expect(commline.deliverCount == 2, "commline was tried again")
  }
}
