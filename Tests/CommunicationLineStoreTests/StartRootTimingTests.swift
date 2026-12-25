import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// A letter has the roots its start had when it was written: a used-up root that reaches the start
/// later takes nothing from the letters written before it.
struct StartRootTimingTests {
  private let world: StartWorld
  private var fixture: MessagingFixture { world.fixture }

  /// The head starts alpha, alpha writes to its peer (letter 2), then a letter of the head whose
  /// root (3) is used up joins the open start of alpha.
  init() throws {
    world = try StartWorld()
    try world.set("limits.starts.root", 3)
    try world.rule(fixture.alpha, by: fixture.alphaHead)
    try world.rule(fixture.alphaPeer, by: fixture.alpha)
    try world.idle(fixture.alpha, pid: 100)
    try world.idle(fixture.alphaPeer, pid: 101)
    try fixture.mail(from: fixture.alphaHeadToken, to: fixture.alpha)
    _ = try admitted(try world.reserve(fixture.alpha))
    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)
    try fixture.identity.raw().execute(
      "INSERT INTO start_roots VALUES (97, 3, 1, 0), (98, 3, 1, 0), (99, 3, 1, 0)")
    try fixture.mail(from: fixture.alphaHeadToken, to: fixture.alpha)
  }

  private func waiting() throws -> [Int] {
    try SQLiteStartRuleStore(store: fixture.identity.store)
      .waiting(after: nil, limit: 10, within: StartReach(depth: 3, root: 3))
      .filter { $0.principal == fixture.alphaPeer.id }.map(\.count)
  }

  private func roots(of start: Int64) throws -> String {
    try world.text(
      """
      SELECT coalesce(group_concat(root || '/' || charged, ' '), '')
      FROM (SELECT root, charged FROM start_roots WHERE start_id = \(start) ORDER BY root)
      """)
  }

  @Test func test_aLetterWrittenBeforeAUsedUpRootJoined_stillCounts() throws {
    #expect(try waiting() == [1], "the peer waits for it")

    let start = try admitted(try world.reserve(fixture.alphaPeer))

    #expect(start.letters == 1, "and is started by it")
    #expect(try roots(of: start.start) == "1/1", "it has the roots it was written with")
  }

  @Test func test_aLetterWrittenAfterAUsedUpRootJoined_doesNotCount() throws {
    _ = try admitted(try world.reserve(fixture.alphaPeer))
    try fixture.identity.raw().execute(
      """
      UPDATE starts SET ended_at_ms = 2, outcome = 'turn_ended'
      WHERE agent = '\(fixture.alphaPeer.id.rawValue)' AND ended_at_ms IS NULL
      """)

    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)

    #expect(try waiting() == [], "nothing that can start the peer")
    #expect(reason(try world.reserve(fixture.alphaPeer)) == .nothingWaits, "its root is used up")
  }
}
