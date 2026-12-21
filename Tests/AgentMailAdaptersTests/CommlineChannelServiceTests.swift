import AgentMailCommlineChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

private let mailID = "99999999-9999-4999-8999-999999999999"

private struct Pair {
  let service: CommlineTestService
  let alice: CommlineTestService.Agent
  let bob: CommlineTestService.Agent

  init() async throws {
    service = try await CommlineTestService.start()
    alice = try await service.addAgent(family: "fam", name: "alice")
    bob = try await service.addAgent(family: "fam", name: "bob")
  }

  var alicePeer: Peer {
    Peer(name: "alice", role: "A", principalID: alice.principalID, mode: .commline)
  }
  var bobPeer: Peer { Peer(name: "bob", role: "B", principalID: bob.principalID, mode: .commline) }

  func channel(for agent: CommlineTestService.Agent, peers: [Peer]) -> CommlineChannel {
    CommlineChannel(
      config: AgentSettings.CommlineChannel(
        binary: service.commlineBinary, store: service.store, principalID: agent.principalID,
        tokenFile: agent.tokenFile),
      peers: peers, runner: FoundationProcessRunner(), timeout: .seconds(hangGuard))
  }
}

@Suite struct CommlineChannelServiceTests {
  private let mail = OutgoingMail(
    mailID: mailID, tag: "INFO", subject: "Hello there", body: "line one\n\nline three  ",
    route: .commline)

  @Test func aBodyOfControlCharactersNearTheLimitIsReadWhole() async throws {
    let pair = try await Pair()
    // Each of these bytes takes six in JSON, so the answer is far longer than the body.
    let body = String(repeating: "\u{01}", count: 250_000)
    let large = OutgoingMail(
      mailID: mailID, tag: "INFO", subject: "Large", body: body, route: .commline)
    let sender = pair.channel(for: pair.alice, peers: [pair.bobPeer])
    let receiver = pair.channel(for: pair.bob, peers: [pair.alicePeer])
    #expect(try await sender.deliver(large, to: pair.bobPeer) == .delivered, "sent")
    let pending = try await receiver.pending()

    let full = try await receiver.readCopy(try #require(pending.first, "one pending"))

    #expect(full.body == body, "the body arrives whole")
  }

  @Test func aMessageTravelsWithItsMailIDAndBodyAndIsAcknowledged() async throws {
    let pair = try await Pair()
    let sender = pair.channel(for: pair.alice, peers: [pair.bobPeer])
    let receiver = pair.channel(for: pair.bob, peers: [pair.alicePeer])

    #expect(
      try await sender.deliver(mail, to: pair.bobPeer) == .delivered, "first send is delivered")
    let pending = try await receiver.pending()
    try #require(pending.count == 1, "bob has one pending message")
    #expect(
      pending[0].key == ItemKey(mailID: mailID, sender: "alice"),
      "commline carries the Mail-Id itself")
    #expect(
      pending[0].from == "alice" && pending[0].fromResolved, "sender resolved through the book")
    #expect(pending[0].tag == "INFO" && pending[0].subject == "Hello there", "subject split")
    let full = try await receiver.readCopy(pending[0])
    #expect(full.body == "line one\n\nline three  ", "the body is exact and has no Mail-Id line")

    let acked = try await receiver.acknowledge(handled: LedgerSnapshot(handled: ["mid:\(mailID)"]))
    #expect(acked == [ItemKey(mailID: mailID, sender: "alice")], "the copy was acknowledged")
    #expect(try await receiver.pending().isEmpty, "commline pending is 0 afterwards")
    let raw = try await pair.service.run(["inbox"], as: pair.bob)
    #expect(!raw.stdout.contains(mailID), "the service agrees")
  }

  @Test func aRepeatedSendOfTheSameMailIDIsRefusedByCommlineAndCountsAsDelivered() async throws {
    let pair = try await Pair()
    let sender = pair.channel(for: pair.alice, peers: [pair.bobPeer])
    _ = try await sender.deliver(mail, to: pair.bobPeer)
    #expect(try await sender.deliver(mail, to: pair.bobPeer) == .alreadyThere, "duplicate_mail_id")
    let receiver = pair.channel(for: pair.bob, peers: [])
    #expect(try await receiver.pending().count == 1, "still exactly one message")
  }

  @Test func onlyHandledCopiesAreAcknowledged() async throws {
    let pair = try await Pair()
    let sender = pair.channel(for: pair.alice, peers: [pair.bobPeer])
    let other = OutgoingMail(
      mailID: "88888888-8888-4888-8888-888888888888", tag: "T", subject: "second", body: "b",
      route: .commline)
    _ = try await sender.deliver(mail, to: pair.bobPeer)
    _ = try await sender.deliver(other, to: pair.bobPeer)
    let receiver = pair.channel(for: pair.bob, peers: [])
    _ = try await receiver.acknowledge(handled: LedgerSnapshot(handled: ["mid:\(mailID)"]))
    let left = try await receiver.pending()
    #expect(
      left.map(\.key.value) == ["88888888-8888-4888-8888-888888888888"], "the unhandled one stays")
  }

  @Test func aStoppedServiceIsAReadableChannelFault() async throws {
    let pair = try await Pair()
    await pair.service.stop()
    let receiver = pair.channel(for: pair.bob, peers: [])
    do {
      _ = try await receiver.pending()
      Issue.record("pending must fail while the service is down")
    } catch {
      #expect("\(error)".contains("unreachable"), "the reason says unreachable: \(error)")
    }
  }

  @Test func aRefusedTokenIsReportedAsAuthentication() async throws {
    let pair = try await Pair()
    _ = try await pair.service.run(["principal", "list", "--json"])
    let broken = CommlineChannel(
      config: AgentSettings.CommlineChannel(
        binary: pair.service.commlineBinary, store: pair.service.store,
        principalID: pair.bob.principalID, tokenFile: pair.service.root + "/missing.token"),
      peers: [], runner: FoundationProcessRunner(), timeout: .seconds(hangGuard))
    do {
      try await broken.probe()
      Issue.record("a missing token file must fail")
    } catch {
      #expect("\(error)".contains("token file unusable"), "exit 10 is named: \(error)")
    }
  }
}
