import AgentMailApplication
import AgentMailCommlineChannel
import AgentMailDomain
import AgentMailShared
import AgentMailTestSupport
import Foundation
import Testing

/// What every transport owes the facade. A change to one of them is held to the same behaviour.
enum Transport: CaseIterable {
  case file, commline, memory
}

private let first = "c1111111-1111-4111-8111-111111111111"
private let second = "c2222222-2222-4222-8222-222222222222"

/// Two ends of one transport: `alice` sends to `bob`.
private struct World {
  let sender: any Channel
  let receiver: any Channel
  let bob: Peer
  /// Kept alive for as long as the channels: the folder of the mailbox or the service.
  let holds: Any

  init(_ transport: Transport) async throws {
    switch transport {
    case .file:
      let folder = TemporaryFolder()
      folder.write("box/MAILBOX.md", "")
      sender = makeChannel(folder, role: "ALPHA", lockTimeout: hangGuard)
      receiver = makeChannel(folder, role: "BETA", lockTimeout: hangGuard)
      bob = AgentMailAdaptersTests.bob
      holds = folder
    case .commline:
      let service = try await CommlineTestService.start()
      let alice = try await service.addAgent(family: "fam", name: "alice")
      let other = try await service.addAgent(family: "fam", name: "bob")
      let peers = [
        Peer(name: "alice", role: "ALPHA", principalID: alice.principalID, mode: .commline),
        Peer(name: "bob", role: "BETA", principalID: other.principalID, mode: .commline),
      ]
      func channel(for agent: CommlineTestService.Agent) -> CommlineChannel {
        CommlineChannel(
          config: AgentSettings.CommlineChannel(
            binary: service.commlineBinary, store: service.store, principalID: agent.principalID,
            tokenFile: agent.tokenFile),
          peers: peers, runner: FoundationProcessRunner(), timeout: .seconds(hangGuard))
      }
      sender = channel(for: alice)
      receiver = channel(for: other)
      bob = peers[1]
      holds = service
    case .memory:
      let store = MemoryMail()
      sender = MemoryChannel(store: store, owner: "alice")
      receiver = MemoryChannel(store: store, owner: "bob")
      bob = AgentMailAdaptersTests.bob
      holds = store
    }
  }
}

private final class MemoryMail: @unchecked Sendable {
  struct Entry {
    let to: String
    let from: String
    let mail: OutgoingMail
    var acknowledged = false
  }
  private let lock = NSLock()
  private var entries: [Entry] = []
  func with<T>(_ change: (inout [Entry]) -> T) -> T { lock.withLock { change(&entries) } }
}

/// A third transport that keeps its mail in memory: it shows what the expectations ask of a
/// channel without a file or a service in the way.
private struct MemoryChannel: Channel {
  let id: ChannelID = .file
  let store: MemoryMail
  let owner: String

  func deliver(_ mail: OutgoingMail, to peer: Peer) async throws -> DeliveryResult {
    guard peer.role != nil else { throw ChannelError.refused("peer \(peer.name) has no identity") }
    return store.with { entries in
      if entries.contains(where: { $0.from == owner && $0.mail.mailID == mail.mailID }) {
        return .alreadyThere
      }
      entries.append(MemoryMail.Entry(to: peer.name, from: owner, mail: mail))
      return .delivered
    }
  }

  func pending() async throws -> [ChannelCopy] {
    store.with { entries in
      entries.filter { $0.to == owner && !$0.acknowledged }.map { entry in
        ChannelCopy(
          channel: id, key: ItemKey(mailID: entry.mail.mailID, sender: entry.from),
          reference: entry.mail.mailID, from: entry.from, fromResolved: true, tag: entry.mail.tag,
          subject: entry.mail.subject, receivedMs: 0, body: nil, parsed: true)
      }
    }
  }

  func readCopy(_ copy: ChannelCopy) async throws -> ChannelCopy {
    let body = store.with { entries in
      entries.first { $0.to == owner && $0.mail.mailID == copy.reference }?.mail.body
    }
    guard let body else { throw ChannelError.unavailable("no such copy") }
    return ChannelCopy(
      channel: copy.channel, key: copy.key, reference: copy.reference, from: copy.from,
      fromResolved: copy.fromResolved, tag: copy.tag, subject: copy.subject,
      receivedMs: copy.receivedMs, body: body, parsed: copy.parsed)
  }

  func acknowledge(handled: LedgerSnapshot) async throws -> [ItemKey] {
    let keys = try await pending().map(\.key).filter { handled.contains($0) }
    store.with { entries in
      for index in entries.indices
      where entries[index].to == owner
        && keys.contains(where: { $0.value == entries[index].mail.mailID })
      {
        entries[index].acknowledged = true
      }
    }
    return keys
  }

  func probe() async throws {}
}

@Suite struct ChannelContractTests {
  private func mail(_ id: String, subject: String) -> OutgoingMail {
    OutgoingMail(
      mailID: id, tag: "INFO", subject: subject, body: "line one\n\nline three", route: .dual)
  }

  @Test(arguments: Transport.allCases)
  func aDeliveredMailWaitsForItsRecipientWithItsNameAndBody(_ transport: Transport) async throws {
    let world = try await World(transport)
    try await world.receiver.probe()

    let result = try await world.sender.deliver(mail(first, subject: "Hello"), to: world.bob)
    let pending = try await world.receiver.pending()

    #expect(result == .delivered, "the first send is delivered")
    let copy = try #require(pending.first, "one copy waits")
    #expect(pending.count == 1, "and only one")
    #expect(try await world.sender.pending().isEmpty, "nothing waits for the sender")
    #expect(copy.key.value == first, "the Mail-Id is the key")
    #expect(copy.from == "alice" && copy.fromResolved, "the sender is named")
    #expect(copy.tag == "INFO" && copy.subject == "Hello", "tag and subject are apart")
    let read = try await world.receiver.readCopy(copy)
    #expect(read.body == "line one\n\nline three", "the body is the one sent")
    withExtendedLifetime(world.holds) {}
  }

  @Test(arguments: Transport.allCases)
  func theSameMailSentAgainIsNotASecondCopy(_ transport: Transport) async throws {
    let world = try await World(transport)
    _ = try await world.sender.deliver(mail(first, subject: "Hello"), to: world.bob)

    let again = try await world.sender.deliver(mail(first, subject: "Hello"), to: world.bob)

    #expect(again == .alreadyThere, "the transport says it holds it")
    #expect(try await world.receiver.pending().count == 1, "and writes no second copy")
    withExtendedLifetime(world.holds) {}
  }

  @Test(arguments: Transport.allCases)
  func anAcknowledgedMailLeavesAndTheOtherStays(_ transport: Transport) async throws {
    let world = try await World(transport)
    // Sent in the reverse of their Mail-Id order, so that "oldest first" is not a sort by id.
    _ = try await world.sender.deliver(mail(second, subject: "Two"), to: world.bob)
    _ = try await world.sender.deliver(mail(first, subject: "One"), to: world.bob)
    #expect(
      try await world.receiver.pending().map(\.key.value) == [second, first], "oldest first")
    let none = try await world.receiver.acknowledge(handled: LedgerSnapshot(handled: []))
    #expect(none.isEmpty, "nothing handled, nothing acknowledged")
    #expect(try await world.receiver.pending().count == 2, "both still wait")

    let acknowledged = try await world.receiver.acknowledge(
      handled: LedgerSnapshot(handled: ["mid:\(second)"]))

    #expect(acknowledged.map(\.value) == [second], "the handled one is acknowledged")
    #expect(try await world.receiver.pending().map(\.key.value) == [first], "the other waits")
    withExtendedLifetime(world.holds) {}
  }

  @Test(arguments: Transport.allCases)
  func aPeerWithoutAnIdentityIsRefused(_ transport: Transport) async throws {
    let world = try await World(transport)
    let stranger = Peer(name: "eve", role: nil, principalID: nil, mode: nil)

    await #expect {
      _ = try await world.sender.deliver(mail(first, subject: "Hello"), to: stranger)
    } throws: { error in
      if case ChannelError.refused = error { true } else { false }
    }
    #expect(try await world.receiver.pending().isEmpty, "nothing was written")
    withExtendedLifetime(world.holds) {}
  }
}
