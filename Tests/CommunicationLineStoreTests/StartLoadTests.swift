import CommunicationLineApplication
import CommunicationLineDomain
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
}
