import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// Who has pending letters that a live right to start counts.
struct StartWaitingStoreTests {
  private let instant = Date(timeIntervalSince1970: 1_800_000_000)
  private let reach = StartReach(depth: 3, root: 6)

  private func waiting(_ world: MessagingFixture) throws -> [WaitingAgent] {
    try SQLiteStartRuleStore(store: world.identity.store).waiting(
      after: nil, limit: 100, within: reach)
  }

  private func allow(_ world: MessagingFixture, _ agent: Principal, _ source: StartSource) throws {
    _ = try SQLiteStartRuleStore(store: world.identity.store).add(
      agent: agent.id, source: source, kind: .wake, at: instant)
  }

  private func openSending(_ world: MessagingFixture, from: String, to: String) throws {
    try world.rights.allowSending(from: from, to: to, ownerToken: world.owner)
  }

  @Test func test_aLetterOfTheSource_makesTheAgentWait() throws {
    let world = try MessagingFixture()
    try allow(world, world.alpha, .principal(world.alphaPeer.id))
    try world.mail(from: world.alphaPeerToken, to: world.alpha)
    let oldest = world.clock.now()
    world.clock.instant += 60
    try world.mail(from: world.alphaPeerToken, to: world.alpha)

    let entry = try #require(try waiting(world).first, "alpha waits")

    #expect(entry.principal == world.alpha.id, "who")
    #expect(entry.kinds == [.wake], "what may be done")
    #expect(entry.count == 2, "both letters")
    #expect(entry.oldestAt == oldest, "the oldest of them")
  }

  @Test func test_theAgentsOwnLetter_doesNotCountForARuleOfItsFamily() throws {
    let world = try MessagingFixture()
    try allow(world, world.alpha, .family("A"))
    try world.mail(from: world.alphaToken, to: world.alpha)

    #expect(try waiting(world).isEmpty, "an agent never starts itself")
  }

  @Test func test_aLetterStoredBeforeTheRule_doesNotCount_alsoWhenTheClockSaysLater() throws {
    let world = try MessagingFixture()
    world.clock.instant += 3600
    try world.mail(from: world.alphaPeerToken, to: world.alpha)

    try allow(world, world.alpha, .principal(world.alphaPeer.id))

    #expect(try waiting(world).isEmpty, "the letter was there before the rule")
  }

  @Test func test_aRuleRemovedAndAddedAgain_doesNotReviveTheOldMail() throws {
    let world = try MessagingFixture()
    let store = SQLiteStartRuleStore(store: world.identity.store)
    let first = try store.add(
      agent: world.alpha.id, source: .family("A"), kind: .wake, at: instant)
    try world.mail(from: world.alphaPeerToken, to: world.alpha)
    try store.revoke(id: first, at: instant)

    #expect(try waiting(world).isEmpty, "a revoked rule counts nothing")
    try allow(world, world.alpha, .family("A"))
    #expect(try waiting(world).isEmpty, "the new rule starts after that letter")
  }

  @Test func test_aFamilyRule_doesNotCoverAnotherFamily() throws {
    let world = try MessagingFixture()
    try openSending(world, from: "B", to: "A")
    try allow(world, world.alpha, .family("A"))
    try world.mail(from: world.betaToken, to: world.alpha)

    #expect(try waiting(world).isEmpty, "beta is of another family")
  }

  @Test func test_aDisabledSender_doesNotCount() throws {
    let world = try MessagingFixture()
    try allow(world, world.alpha, .family("A"))
    try world.mail(from: world.alphaPeerToken, to: world.alpha)

    try world.identity.service.disablePrincipal(world.alphaPeer.id, ownerToken: world.owner)

    #expect(try waiting(world).isEmpty, "the sender is disabled")
  }

  @Test func test_anAcknowledgedLetter_andARecipientWithoutARule_doNotCount() throws {
    let world = try MessagingFixture()
    try allow(world, world.alpha, .family("A"))
    let letter = try world.mail(from: world.alphaPeerToken, to: world.alpha)
    try world.mail(from: world.alphaPeerToken, to: world.alphaHead)

    try world.messages.acknowledge(token: world.alphaToken, messageID: letter)

    #expect(try waiting(world).isEmpty, "nothing is pending under a rule")
  }

  @Test func test_twoRulesThatCoverOneLetter_countItOnce() throws {
    let world = try MessagingFixture()
    try allow(world, world.alpha, .family("A"))
    try allow(world, world.alpha, .principal(world.alphaPeer.id))
    try world.mail(from: world.alphaPeerToken, to: world.alpha)

    #expect(try waiting(world).map(\.count) == [1], "one letter, one count")
  }

  @Test func test_theOrderIsThatOfTheOldestLetters_andACursorContinuesIt() throws {
    let world = try MessagingFixture()
    let store = SQLiteStartRuleStore(store: world.identity.store)
    try allow(world, world.alpha, .family("A"))
    try allow(world, world.alphaHead, .family("A"))
    try world.mail(from: world.alphaPeerToken, to: world.alphaHead)
    world.clock.instant += 60
    try world.mail(from: world.alphaPeerToken, to: world.alpha)

    let first = try store.waiting(after: nil, limit: 1, within: reach)
    let entry = try #require(first.first, "the first page")
    let second = try store.waiting(
      after: entry.cursor, limit: 1, within: reach)

    #expect(first.map(\.principal) == [world.alphaHead.id], "the oldest letter first")
    #expect(second.map(\.principal) == [world.alpha.id], "then the next")
  }

  @Test func test_agentsWhoseOldestLetterIsOne_arePagedByTheirIDs() throws {
    let world = try MessagingFixture()
    let store = SQLiteStartRuleStore(store: world.identity.store)
    try allow(world, world.alpha, .family("A"))
    try allow(world, world.alphaHead, .family("A"))
    _ = try world.messages.send(
      token: world.alphaPeerToken, to: [world.alpha.id, world.alphaHead.id], subject: "s",
      body: "b")

    let first = try store.waiting(after: nil, limit: 1, within: reach)
    let entry = try #require(first.first, "the first page")
    let second = try store.waiting(after: entry.cursor, limit: 1, within: reach)

    #expect(
      Set((first + second).map(\.principal)) == [world.alpha.id, world.alphaHead.id],
      "each agent once")
  }

  @Test func test_theQuery_walksTheRulesAndNotEveryPendingDelivery() throws {
    let world = try MessagingFixture()

    let plan = try world.identity.raw().plan(of: SQLiteStartRuleStore.waitingSQL)

    #expect(plan.contains("deliveries_by_recipient"), "deliveries are found by recipient: \(plan)")
    #expect(!plan.contains("SCAN d"), "no walk over all deliveries: \(plan)")
    #expect(plan.contains("message_seq>?"), "the range begins at the mark: \(plan)")
    #expect(plan.contains("starts_by_mark"), "the mark is found by index: \(plan)")
  }

  /// A world with one waiting letter of the peer, and the store to change what was noted.
  private func oneLetter() throws -> (MessagingFixture, RawDatabase) {
    let world = try MessagingFixture()
    try allow(world, world.alpha, .principal(world.alphaPeer.id))
    try world.mail(from: world.alphaPeerToken, to: world.alpha)
    return (world, try world.identity.raw())
  }

  /// A start `id` of `agent` with the mark `mark`.
  private func ended(_ database: RawDatabase, _ id: Int, _ agent: Principal, mark: Int?) throws {
    try database.execute(
      """
      INSERT INTO starts (id, agent, kind, session_id, client_pid, client_pid_start_ms,
        reserved_at_ms, warmth, reserved_cents, depth, ended_at_ms, outcome, shown_through)
      VALUES (\(id), '\(agent.id.rawValue)', 'wake', 's', 1, 1, 1, 'warm', 0, 0, 2, 'turn_ended',
        \(mark.map(String.init) ?? "NULL"))
      """)
  }

  @Test func test_aLetterAStartHasSeen_doesNotMakeItsAgentWait() throws {
    let (world, database) = try oneLetter()
    try ended(database, 1, world.alpha, mark: 1)

    #expect(try waiting(world).isEmpty, "a letter at or under the mark never counts again")
  }

  @Test func test_aLetterAboveTheMarks_orSeenByAStartOfAnother_stillCounts() throws {
    let (world, database) = try oneLetter()
    try ended(database, 1, world.alpha, mark: nil)
    try ended(database, 2, world.alphaHead, mark: 1)

    #expect(try waiting(world).map(\.count) == [1], "neither one used it up for alpha")
  }

  @Test func test_aLetterTooDeepOrOfUnknownDepth_doesNotCount() throws {
    let (world, database) = try oneLetter()
    try database.execute("DROP TRIGGER messages_are_immutable")

    try database.execute("UPDATE messages SET depth = 4")
    #expect(try waiting(world).isEmpty, "deeper than the reach")
    try database.execute("UPDATE messages SET depth = NULL")
    #expect(try waiting(world).isEmpty, "stored before the depth was")
    try database.execute("UPDATE messages SET depth = 3")
    #expect(try waiting(world).count == 1, "at the reach it counts")
  }

  @Test func test_aLetterWhoseRootIsUsedUp_doesNotCount() throws {
    let (world, database) = try oneLetter()
    for start in 1...5 {
      try database.execute("INSERT INTO start_roots VALUES (\(start), 1, 1, 0)")
    }
    #expect(try waiting(world).count == 1, "five of six")

    try database.execute("INSERT INTO start_roots VALUES (6, 1, 1, 0)")

    #expect(try waiting(world).isEmpty, "all six used")
  }

  @Test func test_aLimitThatPassesWithTime_doesNotHideAnAgent() throws {
    let (world, database) = try oneLetter()
    try ended(database, 1, world.alpha, mark: nil)
    try database.execute(
      "INSERT INTO start_senders VALUES (1, '\(world.alphaPeer.id.rawValue)')")
    try database.execute("UPDATE starts SET reserved_at_ms = 1800000000000, warmth = 'cold'")

    #expect(try waiting(world).count == 1, "the count limits are not asked here")
  }
}
