import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// Ten agents that may all start each other and answer at once. Nothing but the limits ends it.
struct StartCircleTests {
  private struct Member {
    let principal: Principal
    let token: CredentialToken
    let pid: Int32
  }

  private let world: StartWorld
  private let presence: PresenceService
  private let members: [Member]

  init() throws {
    let world = try StartWorld()
    self.world = world
    let fixture = world.fixture
    presence = PresenceService(
      store: world.presences, authenticator: fixture.identity.service,
      processes: fixture.processes, userID: UInt32(geteuid()), clock: fixture.clock,
      observer: StartEndingService(
        ledger: SQLiteStartLedger(store: fixture.identity.store), processes: fixture.processes,
        authenticator: fixture.identity.service, clock: fixture.clock),
      transactions: SQLiteTransactionRunner(store: fixture.identity.store))
    members = try (0..<10).map { index in
      let principal = try fixture.identity.service.createPrincipal(
        family: "C", role: "agent", displayName: "member \(index)", ownerToken: fixture.owner)
      let token = try fixture.identity.service.issueCredential(
        for: principal.id, ownerToken: fixture.owner)
      return Member(principal: principal, token: token, pid: Int32(200 + index))
    }
    for member in members {
      fixture.processes.run(member.pid, startedAt: 5000)
      _ = try SQLiteStartRuleStore(store: fixture.identity.store).add(
        agent: member.principal.id, source: .family("C"), kind: .wake, at: world.now)
    }
    // Only the root and depth limits are left to stop the circle.
    for key in ["warm.principal", "warm.global", "cold.principal", "cold.global", "pair"] {
      try world.set("limits.starts.\(key)", 1000)
    }
    try world.set("limits.starts.budget.short", 10_000_000)
    try world.set("limits.starts.budget.week", 100_000_000)
  }

  private func report(_ member: Member, _ turn: TurnState) throws {
    try presence.report(
      SessionReport(
        client: "c", coverage: .turnEnd, sessionID: "s", state: .open, turn: turn,
        processID: Int64(member.pid)),
      token: member.token)
  }

  private func writeToAllOthers(_ member: Member) throws {
    _ = try world.fixture.messages.send(
      token: member.token,
      to: members.map(\.principal.id).filter { $0 != member.principal.id }, subject: "s",
      body: "b")
  }

  /// Rounds of: start everyone who may, let them all write to everyone, let them all finish.
  private func starts() throws -> Int {
    for member in members { try report(member, .idle) }
    try writeToAllOthers(members[0])
    var total = 0
    for _ in 0..<100 {
      let woken = try members.filter { member in
        guard case .admitted = try world.reserve(member.principal) else { return false }
        return true
      }
      if woken.isEmpty { return total }
      total += woken.count
      for member in woken { try report(member, .busy) }
      for member in woken { try writeToAllOthers(member) }
      for member in woken { try report(member, .idle) }
    }
    try #require(Bool(false), "the circle did not stop: \(total) starts")
    return total
  }

  @Test func test_oneLetter_leadsToSixStarts() throws {
    #expect(try starts() == 6, "the starts its one root has")
    #expect(try world.fixture.count("starts") == 6, "each is written")
  }

  @Test func test_withRootsToSpare_theDepthEndsTheCircle() throws {
    try world.set("limits.starts.root", 1000)

    #expect(try starts() == 19, "nine by the first letter, ten by the replies to it")
    #expect(
      try world.fixture.identity.raw().integer("SELECT min(depth) FROM starts WHERE id > 9") > 3,
      "a turn that saw the whole round is past the depth: its letters start nobody")
  }
}
