import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// An agent may have as many pending letters as its quota allows; a reservation must still answer.
struct StartLoadTests {
  @Test func test_reservingOverAFullQuota_staysWithinTheRequestDeadline() throws {
    let world = try StartWorld()
    let agent = world.fixture.alpha
    try world.rule(agent, by: world.fixture.alphaPeer)
    try world.idle(agent)
    let raw = try world.fixture.identity.raw()
    try raw.execute(
      """
      INSERT INTO messages (id, sender, mail_id, subject, body, created_at_ms, depth)
      WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 100000)
      SELECT 'm' || i, '\(world.fixture.alphaPeer.id.rawValue)', 'mail' || i, 's', 'b', i, 0 FROM n
      """)
    try raw.execute(
      """
      INSERT INTO deliveries (message_seq, recipient, state)
      SELECT seq, '\(agent.id.rawValue)', 'pending' FROM messages
      """)
    guard
      case .integer(let deadline) = try world.fixture.settings.serviceValue(
        of: "service.request_deadline")
    else {
      try #require(Bool(false), "the deadline is a number")
      return
    }
    var answer: StartAnswer?

    let taken = try ContinuousClock().measure { answer = try world.reserve(agent) }

    #expect(try admitted(try #require(answer)).letters == 100_000, "every letter counted")
    #expect(taken < .seconds(deadline), "answered within the deadline: \(taken)")
  }

  @Test func test_listingTheLatest_overAFullQuotaAndTenThousandStarts_usesTheIndexes() throws {
    let world = try StartWorld()
    // With a rule every letter counts, so the list has to look at all of them.
    try world.rule(world.fixture.alpha, by: world.fixture.alphaPeer)
    let agent = world.fixture.alpha.id.rawValue
    let raw = try world.fixture.identity.raw()
    try raw.execute(
      """
      INSERT INTO messages (id, sender, mail_id, subject, body, created_at_ms, depth)
      WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 100000)
      SELECT 'm' || i, '\(world.fixture.alphaPeer.id.rawValue)', 'mail' || i, 's', 'b', i, 0 FROM n
      """)
    try raw.execute(
      """
      INSERT INTO deliveries (message_seq, recipient, state)
      SELECT seq, '\(agent)', 'pending' FROM messages
      """)
    // Ended starts, the last of them with the whole quota under its mark.
    try raw.execute(
      """
      INSERT INTO starts (agent, kind, session_id, client_pid, client_pid_start_ms,
        reserved_at_ms, warmth, reserved_cents, depth, ended_at_ms, outcome, shown_through, letters)
      WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 10000)
      SELECT '\(agent)', 'wake', 's', 1, 1, i, 'warm', 50, 0, i, 'turn_ended', i * 10, 1 FROM n
      """)
    let history = SQLiteStartHistory(store: world.fixture.identity.store)
    var rows: [StartRecord] = []

    let taken = try ContinuousClock().measure {
      rows = try history.records(
        matching: StartQuery(agent: nil, selection: .latest, before: nil), limit: 101)
    }
    let plan = try raw.plan(of: SQLiteStartHistory.listSQL(.latest))

    #expect(rows.map(\.left) == [100_000], "one start is both the newest and the marked one")
    #expect(rows.first?.leftOldestAt == Date(timeIntervalSince1970: 0.001), "the first letter")
    // The runner asks every fifteen seconds.
    #expect(taken < .seconds(1), "a page of the latest: \(taken)")
    for index in ["starts_by_agent", "starts_by_mark", "deliveries_by_recipient"] {
      #expect(plan.contains(index), "\(index): \(plan)")
    }
    print("start.list latest over 100000 pending and 10000 starts: \(taken); \(plan)")
  }
}
