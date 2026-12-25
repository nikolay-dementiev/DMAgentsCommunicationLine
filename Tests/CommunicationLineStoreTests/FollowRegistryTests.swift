import CommunicationLineApplication
import CommunicationLineDomain
import Foundation
import Testing

/// The places of the runs that follow the event stream.
@Suite struct FollowRegistryTests {
  private let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
  private let alice = PrincipalID("alice")
  private let bob = PrincipalID("bob")

  private func registry() -> FollowRegistry { FollowRegistry(clock: clock) }

  @discardableResult
  private func begin(
    _ registry: FollowRegistry, _ principal: PrincipalID, _ run: String, perPrincipal: Int = 2,
    global: Int = 16, cancellation: WaitCancellation = WaitCancellation()
  ) throws -> FollowRequest {
    try registry.begin(
      principal: principal, run: run, cancellation: cancellation, perPrincipalLimit: perPrincipal,
      globalLimit: global)
  }

  @Test func test_begin_takesAPlaceForANewRun_andReusesItForTheNextRequest() throws {
    let registry = registry()

    let first = try begin(registry, alice, "r1")
    registry.finish(first)
    let second = try begin(registry, alice, "r1")

    #expect(first.isNewRun, "the first request of a run starts it")
    #expect(!second.isNewRun, "a later request finds the place")
  }

  @Test func test_begin_refusesARunPastThePrincipalLimit_butNotAnotherPrincipal() throws {
    let registry = registry()
    try begin(registry, alice, "r1", perPrincipal: 2)
    try begin(registry, alice, "r2", perPrincipal: 2)

    #expect(throws: EventsError.tooManyFollowers, "a third run of the same principal") {
      try begin(registry, alice, "r3", perPrincipal: 2)
    }
    try begin(registry, bob, "r1", perPrincipal: 2)
    try begin(registry, alice, "r1", perPrincipal: 2)
  }

  @Test func test_begin_refusesARunPastTheGlobalLimit() throws {
    let registry = registry()
    try begin(registry, alice, "r1", global: 2)
    try begin(registry, bob, "r1", global: 2)

    #expect(throws: EventsError.tooManyFollowers, "a third run in all") {
      try begin(registry, PrincipalID("carol"), "r1", global: 2)
    }
  }

  @Test func test_begin_withALimitOfZero_admitsNobody() {
    let registry = registry()

    #expect(throws: EventsError.tooManyFollowers, "zero per principal") {
      try begin(registry, alice, "r1", perPrincipal: 0)
    }
    #expect(throws: EventsError.tooManyFollowers, "zero in all") {
      try begin(registry, alice, "r1", global: 0)
    }
  }

  @Test func test_begin_cancelsTheRequestThatIsStillInFlight() throws {
    let registry = registry()
    let older = WaitCancellation()
    let newer = WaitCancellation()
    try begin(registry, alice, "r1", cancellation: older)

    try begin(registry, alice, "r1", cancellation: newer)

    #expect(older.isCancelled, "a run has one request in flight: the older one is told to end")
    #expect(!newer.isCancelled, "the newer one runs")
  }

  @Test func test_finish_ofAReplacedRequest_doesNotEndTheNewerOne() throws {
    let registry = registry()
    let older = try begin(registry, alice, "r1", perPrincipal: 1)
    try begin(registry, alice, "r1", perPrincipal: 1)

    registry.finish(older)
    clock.instant = clock.instant.addingTimeInterval(FollowRegistry.leaseSeconds + 1)

    #expect(throws: EventsError.tooManyFollowers, "the run is still in flight, so its place stays")
    {
      try begin(registry, alice, "r2", perPrincipal: 1)
    }
  }

  @Test func test_aRequestInFlight_keepsItsPlaceBeyondTheLeaseTime() throws {
    let registry = registry()
    try begin(registry, alice, "r1", perPrincipal: 1)

    clock.instant = clock.instant.addingTimeInterval(10 * FollowRegistry.leaseSeconds)

    #expect(throws: EventsError.tooManyFollowers, "a park counts as in flight") {
      try begin(registry, alice, "r2", perPrincipal: 1)
    }
  }

  @Test func test_aPlace_endsWhenTheClockIsSetBackByTheLeaseTime() throws {
    let registry = registry()
    let request = try begin(registry, alice, "r1", perPrincipal: 1)
    registry.finish(request)

    clock.instant = clock.instant.addingTimeInterval(-3_600)

    try begin(registry, alice, "r2", perPrincipal: 1)
  }

  @Test func test_aPlace_isHeldWhenTheClockIsSetBackByLessThanTheLeaseTime() throws {
    let registry = registry()
    let request = try begin(registry, alice, "r1", perPrincipal: 1)
    registry.finish(request)

    clock.instant = clock.instant.addingTimeInterval(-(FollowRegistry.leaseSeconds - 1))

    #expect(throws: EventsError.tooManyFollowers, "a small step back does not free the place") {
      try begin(registry, alice, "r2", perPrincipal: 1)
    }
  }

  @Test func test_aPlace_endsTheLeaseTimeAfterTheLastRequestEnded() throws {
    let registry = registry()
    let request = try begin(registry, alice, "r1", perPrincipal: 1)
    registry.finish(request)

    clock.instant = clock.instant.addingTimeInterval(FollowRegistry.leaseSeconds - 1)
    #expect(throws: EventsError.tooManyFollowers, "just before the end the place is held") {
      try begin(registry, alice, "r2", perPrincipal: 1)
    }
    clock.instant = clock.instant.addingTimeInterval(1)

    try begin(registry, alice, "r2", perPrincipal: 1)
  }

  @Test func test_aPlace_countsTheLeaseTimeFromTheEndOfTheRequest_notFromItsStart() throws {
    let registry = registry()
    let request = try begin(registry, alice, "r1", perPrincipal: 1)
    clock.instant = clock.instant.addingTimeInterval(500)
    registry.finish(request)

    clock.instant = clock.instant.addingTimeInterval(FollowRegistry.leaseSeconds - 1)

    #expect(throws: EventsError.tooManyFollowers, "a long request does not shorten the lease") {
      try begin(registry, alice, "r2", perPrincipal: 1)
    }
  }

  @Test func test_abandon_givesBackThePlaceOfARunThatNeverStarted() throws {
    let registry = registry()
    let request = try begin(registry, alice, "r1", perPrincipal: 1)

    registry.abandon(request)

    #expect(registry.listeningPrincipals().isEmpty, "nothing is held")
  }

  @Test func test_abandon_leavesTheRunToANewerRequestThatReplacedThisOne() throws {
    let registry = registry()
    let older = try begin(registry, alice, "r1")
    let token = WaitCancellation()
    try begin(registry, alice, "r1", cancellation: token)

    registry.abandon(older)

    #expect(registry.listeningPrincipals() == [alice], "the newer request still follows")
    #expect(!token.isCancelled, "and is not told to stop")
  }

  @Test func test_end_givesThePlaceBackAndCancelsTheRequestInFlight() throws {
    let registry = registry()
    let token = WaitCancellation()
    try begin(registry, alice, "r1", perPrincipal: 1, cancellation: token)

    registry.end(principal: alice, run: "r1")
    registry.end(principal: alice, run: "never-started")

    #expect(token.isCancelled, "the request of the ended run stops")
    try begin(registry, alice, "r2", perPrincipal: 1)
  }

  @Test func test_listening_showsTheFollowersWhileTheirLeaseLives() throws {
    let registry = registry()
    let started = clock.instant
    let request = try begin(registry, alice, "r1")
    clock.instant = clock.instant.addingTimeInterval(5)
    try begin(registry, alice, "r2")

    #expect(registry.listeningPrincipals() == [alice], "only the principal that follows")
    #expect(registry.listeningSince(alice) == started, "since its oldest run began")
    #expect(registry.listeningSince(bob) == nil, "another principal does not")
    registry.end(principal: alice, run: "r2")
    registry.finish(request)
    clock.instant = clock.instant.addingTimeInterval(FollowRegistry.leaseSeconds)
    #expect(registry.listeningPrincipals().isEmpty, "nothing listens when every lease ended")
    #expect(registry.listeningSince(alice) == nil, "and nobody is listening since")
  }
}
