import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// Which starts cleanup may delete, and what of them it keeps.
struct StartCleanupTests {
  private let world: StartWorld
  private var fixture: MessagingFixture { world.fixture }
  private let cleanup: CleanupService
  private let letter: MessageID

  init() throws {
    world = try StartWorld()
    cleanup = CleanupService(
      store: SQLiteRetentionStore(store: world.fixture.identity.store),
      settings: world.fixture.settings,
      transactions: SQLiteTransactionRunner(store: world.fixture.identity.store),
      clock: world.fixture.clock, startClock: world.fixture.clock)
    try world.rule(world.fixture.alpha, by: world.fixture.alphaPeer)
    try world.idle(world.fixture.alpha)
    letter = try world.fixture.mail(from: world.fixture.alphaPeerToken, to: world.fixture.alpha)
    _ = try admitted(try world.reserve(world.fixture.alpha))
  }

  private func acknowledge() throws {
    try fixture.messages.acknowledge(token: fixture.alphaToken, messageID: letter)
  }

  private func run(after days: Double) throws {
    fixture.clock.instant += days * 86_400
    _ = try cleanup.run()
  }

  private func counts() throws -> [Int] {
    [try fixture.count("starts"), try fixture.count("start_roots")]
  }

  @Test func test_anEndedOldStartWithNothingPending_isDeletedAndItsRootStaysWithItsLetter() throws {
    try acknowledge()
    try world.endStarts()

    try run(after: 9)

    #expect(try counts() == [0, 1], "the letter is kept, and so is its count")

    try run(after: 100)

    #expect(try counts() == [0, 0], "nothing can reach that root any more")
  }

  @Test func test_anOpenStart_isKeptWhateverItsAge() throws {
    try acknowledge()

    try run(after: 30)

    #expect(try counts().first == 1, "it has not ended")
  }

  @Test func test_aYoungStart_isKept() throws {
    try acknowledge()
    try world.endStarts()

    try run(after: 7.9)

    #expect(try counts().first == 1, "the week window still counts it")
  }

  @Test func test_aStartWhoseLetterIsStillPending_isKept() throws {
    try world.endStarts()

    try run(after: 30)

    #expect(try counts().first == 1, "deleting it would let the letter count again")
  }

  @Test func test_aStartThatALetterNames_isKeptWithItsRoots() throws {
    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)
    try acknowledge()
    try world.endStarts()

    try run(after: 30)

    #expect(try counts() == [1, 1], "the reply takes its roots from it")
  }

  @Test func test_theAgeIsReadFromTheClockOfTheStarts() throws {
    try acknowledge()
    try world.endStarts()
    let jumped = CleanupService(
      store: SQLiteRetentionStore(store: fixture.identity.store), settings: fixture.settings,
      transactions: SQLiteTransactionRunner(store: fixture.identity.store),
      clock: MutableClock(world.now + 30 * 86_400), startClock: fixture.clock)

    _ = try jumped.run()

    #expect(try counts().first == 1, "a wall clock that jumped forward deletes no start")
  }
}
