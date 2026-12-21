import AgentMailCommlineChannel
import AgentMailFileChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

private let mailID = "33333333-3333-4333-8333-333333333333"

private final class Events: EventLog, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [Event] = []
  var kinds: [String] { lock.withLock { items.map(\.kind) } }
  func record(_ event: Event) { lock.withLock { items.append(event) } }
}

private struct Clock1: WallClock { func nowMs() -> Int64 { 1 } }

private struct World {
  let folder = TemporaryFolder()
  let service: CommlineTestService
  let alice: CommlineTestService.Agent
  let bob: CommlineTestService.Agent
  let events = Events()

  init() async throws {
    service = try await CommlineTestService.start()
    alice = try await service.addAgent(family: "fam", name: "alice")
    bob = try await service.addAgent(family: "fam", name: "bob")
    folder.write("box/MAILBOX.md", "")  // creating a mailbox is a setup step, not the facade's
  }

  func bobPeer(_ mode: Mode) -> Peer {
    Peer(name: "bob", role: "BETA", principalID: bob.principalID, mode: mode)
  }

  /// alice's view: her file mailbox and her commline identity.
  func senderSet(bobMode: Mode) -> ChannelSet {
    let peers = [bobPeer(bobMode)]
    let file = FileMailboxChannel(
      config: fileConfig(folder, role: "ALPHA"), peers: peers, timeZone: utc, now: { fixedNow },
      writer: SingleWriteEntryWriter(), lockTimeout: hangGuard)
    let commline = CommlineChannel(
      config: AgentSettings.CommlineChannel(
        binary: service.commlineBinary, store: service.store, principalID: alice.principalID,
        tokenFile: alice.tokenFile),
      peers: peers, runner: FoundationProcessRunner(), timeout: .seconds(hangGuard))
    return ChannelSet(
      channels: [file, commline], peers: peers,
      outbox: JSONOutbox(directory: folder.file("state/outbox")),
      ledger: JSONLLedger(
        path: folder.file("state/ledger.jsonl"), lockPath: folder.file("state/ledger.lock")),
      events: events,
      clock: Clock1(), timeout: .seconds(hangGuard), family: nil
    )
  }

  func send(_ set: ChannelSet) async throws -> SendReport {
    try await set.send(to: "bob", tag: "INFO", subject: "Hi", body: "body text", mailID: mailID)
  }

  var mailbox: String { folder.read("box/MAILBOX.md") ?? "" }
  func bobInbox() async -> String { (try? await service.run(["inbox"], as: bob).stdout) ?? "" }
}

@Suite struct ChannelSetRealChannelsTests {
  @Test func aCommlinePeerReceivesOnlyACommlineCopy() async throws {
    let world = try await World()
    let report = try await world.send(world.senderSet(bobMode: .commline))
    #expect(report.exitStatus == .ok, "delivered on the route")
    #expect(await world.bobInbox().contains(mailID), "the commline copy is there")
    #expect(!world.mailbox.contains(mailID), "no file copy for a commline peer")
  }

  @Test func aFilePeerReceivesOnlyAFileCopy() async throws {
    let world = try await World()
    let report = try await world.send(world.senderSet(bobMode: .file))
    #expect(report.exitStatus == .ok, "delivered on the route")
    #expect(world.mailbox.contains("Mail-Id: \(mailID)"), "the file copy carries the Mail-Id")
    #expect(!(await world.bobInbox().contains(mailID)), "no commline copy for a file peer")
  }

  @Test func aDualPeerWithTheServiceDownGetsTheFileCopyAndExitThree() async throws {
    let world = try await World()
    await world.service.stop()
    let report = try await world.send(world.senderSet(bobMode: .dual))
    #expect(report.exitStatus == .partial, "file delivered, commline failed")
    #expect(world.mailbox.contains("Mail-Id: \(mailID)"), "the file copy was written")
    #expect(world.events.kinds.contains("partial_delivery"), "the partial delivery is recorded")
    let outbox = try JSONOutbox(directory: world.folder.file("state/outbox")).load(mailID: mailID)
    #expect(outbox?.results["commline"] == .failed, "the outbox remembers what is owed")
  }

  @Test func aCommlinePeerWithTheServiceDownFailsOverToFile() async throws {
    let world = try await World()
    await world.service.stop()
    let report = try await world.send(world.senderSet(bobMode: .commline))
    #expect(report.exitStatus == .partial, "delivered only by failover")
    #expect(report.results.last?.role == .failover, "the file copy is the failover")
    #expect(world.mailbox.contains("Mail-Id: \(mailID)"), "the file copy was written")
  }

  @Test func resendAfterTheServiceReturnsDeliversTheCommlineCopyOnceAndNotTheFileOne() async throws
  {
    let world = try await World()
    await world.service.stop()
    let set = world.senderSet(bobMode: .dual)
    _ = try await world.send(set)
    try await world.service.restart()
    let report = try await set.resend(mailID: mailID)
    #expect(report.exitStatus == .ok, "now delivered everywhere")
    #expect(
      world.mailbox.components(separatedBy: "Mail-Id: \(mailID)").count == 2,
      "exactly one file entry")
    #expect(await world.bobInbox().contains(mailID), "the commline copy arrived")
  }
}
