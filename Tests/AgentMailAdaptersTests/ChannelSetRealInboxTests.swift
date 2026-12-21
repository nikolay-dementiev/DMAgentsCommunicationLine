import AgentMailCommlineChannel
import AgentMailFileChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

private let mailID = "44444444-4444-4444-8444-444444444444"

private final class Events: EventLog, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String] = []
  var kinds: [String] { lock.withLock { items } }
  func record(_ event: Event) { lock.withLock { items.append(event.kind) } }
}

private struct Clock1: WallClock { func nowMs() -> Int64 { 1 } }

/// alice sends, bob reads. Both share one mailbox file and one commline service.
private struct World {
  let folder = TemporaryFolder()
  let service: CommlineTestService
  let alice: CommlineTestService.Agent
  let bob: CommlineTestService.Agent
  let bobEvents = Events()

  init() async throws {
    service = try await CommlineTestService.start()
    alice = try await service.addAgent(family: "fam", name: "alice")
    bob = try await service.addAgent(family: "fam", name: "bob")
    folder.write("box/MAILBOX.md", "")  // creating a mailbox is a setup step, not the facade's
  }

  private func commline(_ agent: CommlineTestService.Agent, peers: [Peer]) -> CommlineChannel {
    CommlineChannel(
      config: AgentSettings.CommlineChannel(
        binary: service.commlineBinary, store: service.store, principalID: agent.principalID,
        tokenFile: agent.tokenFile),
      peers: peers, runner: FoundationProcessRunner(), timeout: .seconds(hangGuard))
  }

  private func file(role: String, peers: [Peer]) -> FileMailboxChannel {
    FileMailboxChannel(
      config: fileConfig(folder, role: role), peers: peers, timeZone: utc, now: { fixedNow },
      writer: SingleWriteEntryWriter(), lockTimeout: hangGuard)
  }

  private var bobAsSeenByAlice: Peer {
    Peer(name: "bob", role: "BETA", principalID: bob.principalID, mode: .dual)
  }
  private var aliceAsSeenByBob: Peer {
    Peer(name: "alice", role: "ALPHA", principalID: alice.principalID, mode: .file)
  }

  func aliceSends(to mode: Mode) async throws {
    let peer = Peer(name: "bob", role: "BETA", principalID: bob.principalID, mode: mode)
    let set = ChannelSet(
      channels: [file(role: "ALPHA", peers: [peer]), commline(alice, peers: [peer])], peers: [peer],
      outbox: JSONOutbox(directory: folder.file("alice/outbox")),
      ledger: JSONLLedger(
        path: folder.file("alice/ledger.jsonl"), lockPath: folder.file("alice/l.lock")),
      events: Events(), clock: Clock1(), timeout: .seconds(hangGuard), family: nil
    )
    _ = try await set.send(to: "bob", tag: "INFO", subject: "Hi", body: "hello bob", mailID: mailID)
  }

  func bobSet(events: (any EventLog)? = nil) -> ChannelSet {
    let peers = [aliceAsSeenByBob]
    return ChannelSet(
      channels: [file(role: "BETA", peers: peers), commline(bob, peers: peers)], peers: peers,
      outbox: JSONOutbox(directory: folder.file("bob/outbox")),
      ledger: bobLedger, events: events ?? bobEvents, clock: Clock1(), timeout: .seconds(hangGuard),
      family: nil
    )
  }

  var bobLedger: JSONLLedger {
    JSONLLedger(path: folder.file("bob/ledger.jsonl"), lockPath: folder.file("bob/l.lock"))
  }
  func bobCommlineInbox() async -> String {
    (try? await service.run(["inbox"], as: bob).stdout) ?? ""
  }
}

@Suite struct ChannelSetRealInboxTests {
  @Test func aCommlineMessageIsVisibleToAnAgentWhoseModeIsFile() async throws {
    let world = try await World()
    try await world.aliceSends(to: .commline)
    let report = try await world.bobSet().inbox()
    #expect(report.items.map(\.key.value) == [mailID], "the commline message is listed")
    #expect(report.items.first?.verified == true, "its sender is authenticated by the service")
    #expect(report.exitStatus == .ok, "nothing degraded")
  }

  @Test func acknowledgingADualItemEmptiesCommlineAndMovesTheCursor() async throws {
    let world = try await World()
    try await world.aliceSends(to: .dual)
    let set = world.bobSet()
    let listed = try await set.inbox()
    #expect(listed.items.first?.channels == [.file, .commline], "one item with both copies")
    let ack = try await set.acknowledge(mailID)
    #expect(ack.exitStatus == .ok, "both copies acknowledged")
    #expect(!(await world.bobCommlineInbox().contains(mailID)), "commline pending is 0")
    #expect(
      (world.folder.read("box/BETA.seen") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        != "",
      "the cursor file was written")
    #expect(try await set.inbox().items.isEmpty, "nothing is shown again")
  }

  @Test func acknowledgingWhileCommlineIsDownIsPartialAndTheNextCallFinishesIt() async throws {
    let world = try await World()
    try await world.aliceSends(to: .dual)
    let set = world.bobSet()
    await world.service.stop()
    let ack = try await set.acknowledge(mailID)
    #expect(ack.exitStatus == .partial, "exit 3: handled, commline copy not acknowledged")
    #expect(
      world.bobLedger.snapshot().contains(ItemKey(mailID: mailID, sender: "alice")),
      "the ledger line is durable")
    #expect(world.bobEvents.kinds.contains("ack_copy_failed"), "the failed copy is an event")
    try await world.service.restart()
    #expect(try await set.inbox().items.isEmpty, "the handled item is not shown again")
    #expect(
      !(await world.bobCommlineInbox().contains(mailID)), "the leftover copy was acknowledged")
  }

  @Test func readReturnsTheBodyFromBothChannels() async throws {
    let world = try await World()
    try await world.aliceSends(to: .dual)
    let report = try await world.bobSet().read(mailID)
    #expect(
      report.item.copies.compactMap(\.body).map(ItemMerger.normalize) == [
        "hello bob", "hello bob",
      ],
      "both channels return the body")
    #expect(!report.item.conflict, "the copies agree")
  }

  @Test func theEventLogOfAFullScenarioHoldsNeitherABodyNorAToken() async throws {
    let world = try await World()
    try await world.aliceSends(to: .dual)
    let logPath = world.folder.file("bob/events.jsonl")
    let set = world.bobSet(
      events: JSONLEventLog(path: logPath, op: "scenario", complain: { _ in }))
    await world.service.stop()
    _ = try await set.inbox()
    _ = try await set.acknowledge(mailID)
    let log = try String(contentsOfFile: logPath, encoding: .utf8)
    let token = try String(contentsOfFile: world.bob.tokenFile, encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(!log.isEmpty && log.contains("ack_copy_failed"), "the scenario produced events: \(log)")
    #expect(!log.contains("hello bob"), "no message body in the log")
    #expect(token.count > 8 && !log.contains(token), "no token in the log")
  }
}
