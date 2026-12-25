import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// The right to start, as the store keeps it: one live row per agent and source, the highest letter
/// of the moment, and no rule that outlives a disabled principal.
struct StartRuleStoreTests {
  private let instant = Date(timeIntervalSince1970: 1_800_000_000)

  private func rules(_ world: MessagingFixture) -> SQLiteStartRuleStore {
    SQLiteStartRuleStore(store: world.identity.store)
  }

  private func revoked(_ store: SQLiteStartRuleStore) throws -> [Int64: Bool] {
    Dictionary(
      uniqueKeysWithValues: try store.rules(agent: nil).map { ($0.id, $0.revokedAt != nil) })
  }

  @Test func test_addingALiveRuleAgain_answersItsID_andMakesNoSecondRow() throws {
    let world = try MessagingFixture()
    let store = rules(world)

    let first = try store.add(
      agent: world.alpha.id, source: .family("B"), kind: .wake, at: instant)
    let again = try store.add(
      agent: world.alpha.id, source: .family("B"), kind: .wake, at: instant + 60)

    #expect(again == first, "the live rule is the answer")
    #expect(try world.count("start_rules") == 1, "one row")
  }

  @Test func test_aRuleRemovedAndAddedAgain_isANewRowWithItsOwnBoundary() throws {
    let world = try MessagingFixture()
    let store = rules(world)
    try world.mail(from: world.betaToken, to: world.beta)
    let first = try store.add(
      agent: world.alpha.id, source: .principal(world.beta.id), kind: .wake, at: instant)
    try store.revoke(id: first, at: instant)
    try world.mail(from: world.betaToken, to: world.beta)

    let second = try store.add(
      agent: world.alpha.id, source: .principal(world.beta.id), kind: .wake, at: instant)

    #expect(second != first, "a new rule")
    let raw = try world.identity.raw()
    #expect(
      try raw.integer("SELECT after_seq FROM start_rules WHERE id = \(first)") == 1,
      "the letter stored before the first rule")
    #expect(
      try raw.integer("SELECT after_seq FROM start_rules WHERE id = \(second)") == 2,
      "the letter sent between the two rules does not count for the second")
  }

  @Test(arguments: [
    "'alpha', 'family', 'B', 'resume', 0, 0",
    "'alpha', 'principal', 'alpha', 'wake', 0, 0",
    "'alpha', 'global', '', 'wake', 0, 0",
  ])
  func test_theDatabaseItself_refusesARowThatIsNoRule(values: String) throws {
    let world = try MessagingFixture()
    let row = values.replacingOccurrences(of: "'alpha'", with: "'\(world.alpha.id.rawValue)'")

    #expect(throws: (any Error).self, "\(values)") {
      try world.identity.raw().execute(
        """
        INSERT INTO start_rules (agent, source_kind, source, kind, created_at_ms, after_seq)
        VALUES (\(row))
        """)
    }
  }

  @Test func test_disablingAPrincipal_revokesItsRules_andEnablingDoesNotBringThemBack() throws {
    let world = try MessagingFixture()
    let store = rules(world)
    let asAgent = try store.add(
      agent: world.beta.id, source: .family("A"), kind: .wake, at: instant)
    let asSource = try store.add(
      agent: world.alpha.id, source: .principal(world.beta.id), kind: .wake, at: instant)
    let ofItsFamily = try store.add(
      agent: world.alpha.id, source: .family("B"), kind: .wake, at: instant)

    try world.identity.service.disablePrincipal(world.beta.id, ownerToken: world.owner)
    try world.identity.service.enablePrincipal(world.beta.id, ownerToken: world.owner)

    #expect(
      try revoked(store) == [asAgent: true, asSource: true, ofItsFamily: false],
      "the rules that name the principal are over, the family's rule stays")
  }
}
