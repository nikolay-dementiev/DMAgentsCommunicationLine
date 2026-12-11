import AgentMailDomain
import Testing

@Suite struct RouteTableTests {
  @Test func routeFollowsTheRecipientMode() {
    #expect(RouteTable.route(for: .file) == [.file], "file recipient gets only the file copy")
    #expect(
      RouteTable.route(for: .commline) == [.commline], "commline recipient gets only commline")
    #expect(
      RouteTable.route(for: .dual) == [.file, .commline],
      "dual writes the file first, then commline"
    )
  }

  @Test func unknownModeRoutesToFile() {
    #expect(RouteTable.route(for: nil) == [.file], "an unknown mode fails safe to the file")
  }

  @Test func senderModeIsNotAnInput() {
    // The signature takes only the recipient's mode: routing by the sender's mode cannot happen.
    let toCommlinePeer = RouteTable.route(for: Mode(parsing: "commline"))
    #expect(toCommlinePeer == [.commline], "a commline recipient is reached on commline")
  }

  @Test func modeParsingRejectsUnknownValues() {
    #expect(Mode(parsing: "dual") == .dual, "known value parses")
    #expect(Mode(parsing: "Commline") == nil, "case matters: an unknown spelling is nil")
    #expect(Mode(parsing: "") == nil, "empty is unknown")
  }

  @Test func failoverUsesOtherChannelsThePeerHasAnIdentityOn() {
    let peer = Peer(name: "b", role: "ROLE", principalID: "id", mode: .commline)
    let failover = RouteTable.failover(
      for: peer, route: [.commline], configured: [.file, .commline])
    #expect(failover == [.file], "a commline peer with a role can be reached on the file")
  }

  @Test func failoverSkipsChannelsWithoutIdentityOrConfiguration() {
    let noRole = Peer(name: "b", role: nil, principalID: "id", mode: .commline)
    #expect(
      RouteTable.failover(for: noRole, route: [.commline], configured: [.file, .commline]).isEmpty,
      "no role tag means no file identity")
    let peer = Peer(name: "b", role: "ROLE", principalID: "id", mode: .commline)
    #expect(
      RouteTable.failover(for: peer, route: [.commline], configured: [.commline]).isEmpty,
      "the sender is not set up on the file channel")
    #expect(
      RouteTable.failover(for: peer, route: [.file, .commline], configured: [.file, .commline])
        .isEmpty,
      "channels already on the route are not failover")
  }
}
