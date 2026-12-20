import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// The `events` request on real stores: the park, the wake, the places and the rights of the moment.
@Suite(.timeLimit(.minutes(10))) struct EventFollowServiceTests {
  /// The real signal. It reports each time a follower is about to park and cuts every park to a
  /// short real time, so that a test never waits for `messaging.wait_recheck`.
  private final class SpyChanges: ChangeSignal, @unchecked Sendable {
    let base = InProcessChangeSignal()
    let entered = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var requested: [TimeInterval] = []
    var timeouts: [TimeInterval] { lock.withLock { requested } }

    func ticket() -> ArrivalTicket { base.ticket() }
    func signal() { base.signal() }
    func wait(since ticket: ArrivalTicket, timeout: TimeInterval, cancellation: WaitCancellation?)
      -> ArrivalResult
    {
      lock.withLock { requested.append(timeout) }
      entered.signal()
      return base.wait(since: ticket, timeout: min(timeout, 0.05), cancellation: cancellation)
    }
  }

  /// The services behind the follower are not Sendable; a test uses them from one request at a time.
  private final class Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
  }

  private struct Rig {
    let fixture: MessagingFixture
    let changes = SpyChanges()
    let leases: FollowRegistry
    let follow: EventFollowService

    init() throws {
      fixture = try MessagingFixture()
      leases = FollowRegistry(clock: fixture.clock)
      let events = EventService(
        store: SQLiteEventStore(store: fixture.identity.store),
        rights: SQLiteRightsStore(store: fixture.identity.store),
        authenticator: fixture.identity.service, clock: fixture.clock, frameBytes: 2_097_152)
      follow = EventFollowService(
        events: events, changes: changes, leases: leases, settings: fixture.settings,
        authenticator: fixture.identity.service, clock: fixture.clock)
    }

    /// Stores a message and signals, as the service does after a committed send.
    func mail(from token: CredentialToken, to recipient: Principal, _ subject: String = "s") throws
    {
      try fixture.mail(from: token, to: recipient, subject)
      changes.signal()
    }

    func events(
      _ token: CredentialToken, run: String? = "r1", after: Int64 = 0, wait: TimeInterval = 0,
      end: Bool = false, cancellation: WaitCancellation = WaitCancellation()
    ) throws -> FollowOutcome {
      try follow.events(
        token: token, run: run, after: after, wait: wait, end: end, cancellation: cancellation)
    }

    /// Starts a request on a thread of its own and waits until it is about to park.
    func parked(
      _ token: CredentialToken, run: String = "r1", after: Int64 = 0, wait: TimeInterval = 600,
      cancellation: WaitCancellation = WaitCancellation()
    ) async -> Task<Result<FollowOutcome, any Error>, Never> {
      // The services behind it are not Sendable; each test uses them from one request at a time.
      let box = Unchecked(follow)
      let task = Task {
        await offPool {
          Result {
            try box.value.events(
              token: token, run: run, after: after, wait: wait, end: false,
              cancellation: cancellation)
          }
        }
      }
      _ = await signalled(changes.entered, within: 5)
      return task
    }
  }

  private func positions(_ outcome: FollowOutcome) -> [Int64] {
    outcome.page.events.map(\.position)
  }

  @Test func test_withoutWaiting_theRequestAnswersAtOnce_andTakesNoPlace() throws {
    let rig = try Rig()
    try rig.mail(from: rig.fixture.alphaToken, to: rig.fixture.alphaPeer)

    let outcome = try rig.events(rig.fixture.alphaToken, wait: 0)

    #expect(positions(outcome) == [1], "the page is there")
    #expect(!outcome.startedRun, "no place is taken for a request that does not park")
    #expect(rig.leases.listeningPrincipals().isEmpty, "and nobody is listening")
  }

  @Test func test_aFollowThatFindsEvents_answersAtOnce_andKeepsItsPlace() throws {
    let rig = try Rig()
    try rig.mail(from: rig.fixture.alphaToken, to: rig.fixture.alphaPeer)

    let outcome = try rig.events(rig.fixture.alphaToken, wait: 30)

    #expect(positions(outcome) == [1], "no park when there is something to show")
    #expect(outcome.startedRun, "the run took a place")
    #expect(
      rig.leases.listeningPrincipals() == [rig.fixture.alpha.id],
      "and the caller counts as listening")
  }

  @Test func test_aFollow_parksUntilReadableMailArrives() async throws {
    let rig = try Rig()
    let task = await rig.parked(rig.fixture.alphaToken)

    try rig.mail(from: rig.fixture.alphaPeerToken, to: rig.fixture.alpha, "for alpha")
    let outcome = try await task.value.get()

    #expect(positions(outcome) == [1], "the new message ends the park")
    #expect(outcome.page.through == 1, "and the page ends with it")
  }

  @Test func test_aChangeTheCallerMayNotRead_doesNotEndThePark() async throws {
    let rig = try Rig()
    let task = await rig.parked(rig.fixture.alphaToken)

    try rig.mail(from: rig.fixture.alphaPeerToken, to: rig.fixture.alphaHead, "hidden from alpha")
    let parkedAgain = await signalled(rig.changes.entered, within: 5)
    try rig.mail(from: rig.fixture.alphaPeerToken, to: rig.fixture.alpha, "for alpha")
    let outcome = try await task.value.get()

    #expect(parkedAgain, "the follower looked, found nothing for it and parked again")
    #expect(positions(outcome) == [2], "the next readable event ends the park")
    #expect(outcome.page.through == 2, "its page covers the hidden position too")
  }

  @Test func test_aFollowThatTimesOut_answersWithAnEmptyPageAtTheHead() async throws {
    let rig = try Rig()
    try rig.mail(from: rig.fixture.alphaPeerToken, to: rig.fixture.alphaHead, "hidden from alpha")

    let outcome = try await rig.parked(rig.fixture.alphaToken, wait: 0.05).value.get()

    #expect(outcome.page.events.isEmpty, "nothing readable")
    #expect(outcome.page.through == 1, "everything up to the head was looked at")
    #expect(outcome.page.head == 1, "and the page says where the head is")
  }

  @Test func test_aPark_isCutIntoSlicesOfTheRecheckSetting_andNeverPastTheMaximum() async throws {
    let rig = try Rig()
    let cancellation = WaitCancellation()
    let task = await rig.parked(
      rig.fixture.alphaToken, wait: 3_600, cancellation: cancellation)

    cancellation.cancel()
    _ = try await task.value.get()

    #expect(
      rig.changes.timeouts.allSatisfy { $0 <= 5 },
      "no park is longer than messaging.wait_recheck")
  }

  @Test func test_cancellation_endsThePark() async throws {
    let rig = try Rig()
    let cancellation = WaitCancellation()
    let task = await rig.parked(rig.fixture.alphaToken, cancellation: cancellation)

    cancellation.cancel()
    let outcome = try await task.value.get()

    #expect(outcome.page.events.isEmpty, "a cancelled request shows nothing")
    #expect(outcome.page.through == 0, "and moves nowhere")
  }

  @Test func test_aNewerRequestOfTheRun_endsTheOlderOne() async throws {
    let rig = try Rig()
    let older = await rig.parked(rig.fixture.alphaToken)

    let newer = await rig.parked(rig.fixture.alphaToken)
    let olderOutcome = try await older.value.get()
    try rig.mail(from: rig.fixture.alphaPeerToken, to: rig.fixture.alpha)
    let newerOutcome = try await newer.value.get()

    #expect(olderOutcome.page.events.isEmpty, "the older request was told to end")
    #expect(positions(newerOutcome) == [1], "the newer one still follows")
    #expect(!newerOutcome.startedRun, "and it reused the place of its run")
  }

  @Test func test_end_givesThePlaceBack_andEndsTheRequestInFlight() async throws {
    let rig = try Rig()
    let task = await rig.parked(rig.fixture.alphaToken)

    let ended = try rig.events(rig.fixture.alphaToken, run: "r1", end: true)
    let outcome = try await task.value.get()

    #expect(ended.page.events.isEmpty, "an end shows nothing")
    #expect(outcome.page.events.isEmpty, "the parked request ended")
    #expect(rig.leases.listeningPrincipals().isEmpty, "the place is free")
    #expect(throws: EventsError.invalidRun, "an end names its run") {
      _ = try rig.events(rig.fixture.alphaToken, run: nil, end: true)
    }
  }

  @Test func test_aRunPastThePrincipalLimit_isRefused() throws {
    let rig = try Rig()
    _ = try rig.events(rig.fixture.alphaToken, run: "r1", wait: 30)
    _ = try rig.events(rig.fixture.alphaToken, run: "r2", wait: 30)

    #expect(throws: EventsError.tooManyFollowers, "the limit is two by default") {
      _ = try rig.events(rig.fixture.alphaToken, run: "r3", wait: 30)
    }
    _ = try rig.events(rig.fixture.alphaPeerToken, run: "r1", wait: 30)
    _ = try rig.events(rig.fixture.alphaToken, run: "r3", wait: 0)
  }

  @Test(arguments: ["", "has space", "\u{FC}", String(repeating: "a", count: 65)])
  func test_aRunNameThatIsNotSafe_isRefused(run: String) throws {
    let rig = try Rig()

    #expect(throws: EventsError.invalidRun, "run \"\(run)\"") {
      _ = try rig.events(rig.fixture.alphaToken, run: run, wait: 0)
    }
  }

  @Test func test_aRequestThatParksNeedsARun() throws {
    let rig = try Rig()

    #expect(throws: EventsError.invalidRun, "a park without a run cannot hold a place") {
      _ = try rig.events(rig.fixture.alphaToken, run: nil, wait: 30)
    }
    let plain = try rig.events(rig.fixture.alphaToken, run: nil, wait: 0)
    #expect(plain.page.events.isEmpty, "a plain page needs none")
  }

  @Test func test_aDisabledPrincipal_endsItsParkWithAnError() async throws {
    let rig = try Rig()
    let task = await rig.parked(rig.fixture.alphaToken)

    try rig.fixture.identity.service.disablePrincipal(
      rig.fixture.alpha.id, ownerToken: rig.fixture.owner)
    rig.changes.signal()
    let result = await task.value

    #expect(throws: (any Error).self, "a principal that is off does not keep reading") {
      _ = try result.get()
    }
  }

  @Test func test_aGrantRevokedDuringThePark_hidesWhatItOpened() async throws {
    let rig = try Rig()
    let grant = try rig.fixture.rights.addReadGrant(
      reader: .principal(rig.fixture.beta.id), target: .family("A"), expiresAt: nil,
      ownerToken: rig.fixture.owner)
    let task = await rig.parked(rig.fixture.betaToken, wait: 0.5)

    try rig.fixture.rights.revokeReadGrant(id: grant, ownerToken: rig.fixture.owner)
    try rig.mail(from: rig.fixture.alphaToken, to: rig.fixture.alphaPeer)
    let outcome = try await task.value.get()

    #expect(outcome.page.events.isEmpty, "the grant that opened the mail was gone when it came")
  }
}
