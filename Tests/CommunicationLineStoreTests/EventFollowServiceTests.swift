import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// The `events` request on real stores: the park, the wake, the places and the rights of the moment.
@Suite(.timeLimit(.minutes(10))) struct EventFollowServiceTests {
  /// The real signal. It reports each time a follower is about to park. A park ends when the test
  /// signals, when the request is cancelled, or when the test orders a time-out: never because real
  /// time ran past the slice the follower asked for. The slice is still recorded.
  private final class SpyChanges: ChangeSignal, @unchecked Sendable {
    let base = InProcessChangeSignal()
    let entered = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var requested: [TimeInterval] = []
    private var ended: [ArrivalResult] = []
    var results: [ArrivalResult] { lock.withLock { ended } }
    private var ordered = 0
    private var everyParkTimesOut = false
    /// A park that nobody ends is a failure of the test, found by its time limit; the real wait is
    /// only a ceiling far above anything a slow machine can add.
    private static let ceiling: TimeInterval = 300
    /// The next `count` parks end as timed out at once.
    func orderTimeouts(_ count: Int) { lock.withLock { ordered += count } }
    /// Every park ends as timed out at once, as long as it is set.
    var timesOutEveryPark: Bool {
      get { lock.withLock { everyParkTimesOut } }
      set { lock.withLock { everyParkTimesOut = newValue } }
    }
    var timeouts: [TimeInterval] { lock.withLock { requested } }

    func ticket() -> ArrivalTicket { base.ticket() }
    func signal() { base.signal() }
    func wait(since ticket: ArrivalTicket, timeout: TimeInterval, cancellation: WaitCancellation?)
      -> ArrivalResult
    {
      let timeOut: Bool = lock.withLock {
        requested.append(timeout)
        if everyParkTimesOut { return true }
        if ordered > 0 {
          ordered -= 1
          return true
        }
        return false
      }
      entered.signal()
      let result: ArrivalResult =
        timeOut
        ? .timedOut
        : base.wait(since: ticket, timeout: Self.ceiling, cancellation: cancellation)
      lock.withLock { ended.append(result) }
      return result
    }
  }

  /// The services behind the follower are not Sendable; a test uses them from one request at a time.
  private final class Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
  }

  /// Runs `afterScan` once, right after the first scan of events: a change that lands after the
  /// read of a page and before the park.
  private final class AfterScan: EventStore, @unchecked Sendable {
    let base: any EventStore
    var afterScan: (() throws -> Void)?
    init(base: any EventStore) { self.base = base }
    func scan(after position: Int64, limit: Int) throws -> EventScan {
      let scan = try base.scan(after: position, limit: limit)
      if let hook = afterScan {
        afterScan = nil
        try hook()
      }
      return scan
    }
    func bodies(ofMessages sequences: [Int64]) throws -> [Int64: String] {
      try base.bodies(ofMessages: sequences)
    }
    func names(of principals: Set<PrincipalID>) throws -> [PrincipalID: PrincipalName] {
      try base.names(of: principals)
    }
  }

  private struct Rig {
    let fixture: MessagingFixture
    let changes = SpyChanges()
    let scans: AfterScan
    let leases: FollowRegistry
    let follow: EventFollowService

    init() throws {
      fixture = try MessagingFixture()
      leases = FollowRegistry(clock: fixture.clock)
      scans = AfterScan(base: SQLiteEventStore(store: fixture.identity.store))
      let events = EventService(
        store: scans,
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

    /// Starts a request on a thread of its own and waits until it is about to park. The thread is
    /// started at once, not through the task pool, which a loaded test run can keep busy.
    func parked(
      _ token: CredentialToken, run: String = "r1", after: Int64 = 0, wait: TimeInterval = 600,
      cancellation: WaitCancellation = WaitCancellation()
    ) async -> ParkedRequest {
      let box = Unchecked(follow)
      let request = ParkedRequest {
        Result {
          try box.value.events(
            token: token, run: run, after: after, wait: wait, end: false,
            cancellation: cancellation)
        }
      }
      let entered = await signalled(changes.entered, within: 60)
      #expect(entered, "the request parked")
      return request
    }
  }

  /// A request running on a thread of its own.
  private final class ParkedRequest: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private var outcome: Result<FollowOutcome, any Error>?

    init(_ work: @escaping @Sendable () -> Result<FollowOutcome, any Error>) {
      Thread.detachNewThread { [self] in
        outcome = work()
        done.signal()
      }
    }

    var value: Result<FollowOutcome, any Error> {
      get async {
        await offPool {
          self.done.wait()
          self.done.signal()
          return self.outcome ?? .failure(CancellationError())
        }
      }
    }
  }

  private func positions(_ outcome: FollowOutcome) -> [Int64] {
    outcome.page.events.map(\.position)
  }

  @Test func test_aRequestThatNamesNoRun_answersAtOnce_andTakesNoPlace() throws {
    let rig = try Rig()
    try rig.mail(from: rig.fixture.alphaToken, to: rig.fixture.alphaPeer)

    let outcome = try rig.events(rig.fixture.alphaToken, run: nil, wait: 0)

    #expect(positions(outcome) == [1], "the page is there")
    #expect(!outcome.startedRun, "no place is taken for a request that names no run")
    #expect(rig.leases.listeningPrincipals().isEmpty, "and nobody is listening")
  }

  @Test func test_aRunNamedWithoutAWait_takesItsPlace_andAnswersAtOnce() throws {
    let rig = try Rig()
    try rig.mail(from: rig.fixture.alphaToken, to: rig.fixture.alphaPeer)

    let first = try rig.events(rig.fixture.alphaToken, wait: 0)
    let second = try rig.events(rig.fixture.alphaToken, after: 1, wait: 0)

    #expect(positions(first) == [1], "the page is there")
    #expect(first.startedRun, "the first request of the run took its place")
    #expect(!second.startedRun, "and the next one renews it")
    #expect(rig.leases.listeningPrincipals() == [rig.fixture.alpha.id], "the caller follows")
    #expect(rig.changes.timeouts.isEmpty, "nothing was parked")
  }

  @Test func test_aRunWhoseFirstRequestFails_holdsNoPlace() throws {
    let rig = try Rig()

    #expect(throws: (any Error).self, "a position that was never given") {
      _ = try rig.events(rig.fixture.alphaToken, after: 999, wait: 0)
    }

    #expect(rig.leases.listeningPrincipals().isEmpty, "the run that never started holds nothing")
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
    let parkedAgain = await signalled(rig.changes.entered, within: 60)
    try rig.mail(from: rig.fixture.alphaPeerToken, to: rig.fixture.alpha, "for alpha")
    let outcome = try await task.value.get()

    #expect(parkedAgain, "the follower looked, found nothing for it and parked again")
    #expect(
      rig.changes.timeouts.count == 2,
      "two parks in all: the first, and the one after the change; no slice ran out in between")
    #expect(positions(outcome) == [2], "the next readable event ends the park")
    #expect(outcome.page.through == 2, "its page covers the hidden position too")
  }

  @Test func test_aFollowThatTimesOut_answersWithAnEmptyPageAtTheHead() async throws {
    let rig = try Rig()
    try rig.mail(from: rig.fixture.alphaPeerToken, to: rig.fixture.alphaHead, "hidden from alpha")
    rig.changes.timesOutEveryPark = true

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
    #expect(rig.changes.timeouts.count == 1, "a cancelled request does not park again")

    #expect(outcome.page.events.isEmpty, "a cancelled request shows nothing")
    #expect(outcome.page.through == 0, "and moves nowhere")
  }

  @Test func test_aChangeAfterTheReadAndBeforeThePark_isNotMissed() async throws {
    let rig = try Rig()
    rig.scans.afterScan = {
      try rig.mail(from: rig.fixture.alphaPeerToken, to: rig.fixture.alpha, "late")
    }

    let outcome = try await rig.parked(rig.fixture.alphaToken, wait: 0.3).value.get()

    #expect(positions(outcome) == [1], "the late mail reached the caller")
    #expect(
      rig.changes.results == [.signalled],
      "the follower took its ticket before it read, so its park ended at once")
  }

  @Test func test_aPark_endsAtTheMaximum_whateverTheCallerAsks() async throws {
    let rig = try Rig()
    rig.changes.timesOutEveryPark = true

    let outcome = try await rig.parked(rig.fixture.alphaToken, wait: 3_600).value.get()

    #expect(outcome.page.events.isEmpty, "nothing happened")
    #expect(
      rig.changes.timeouts.count == Int(EventFollowService.maximumPark / 5),
      "sixty seconds in slices of five")
  }

  @Test func test_aRunThatEnded_leavesItsPlaceAfterTheLeaseTime() async throws {
    let rig = try Rig()
    rig.changes.timesOutEveryPark = true
    _ = try await rig.parked(rig.fixture.alphaToken, wait: 0.05).value.get()

    rig.fixture.clock.instant = rig.fixture.clock.instant.addingTimeInterval(
      FollowRegistry.leaseSeconds + 1)

    #expect(rig.leases.listeningPrincipals().isEmpty, "the request was given back when it ended")
  }

  @Test func test_aRunNameOfLettersDigitsHyphenAndUnderscore_isAccepted() throws {
    let rig = try Rig()
    rig.changes.timesOutEveryPark = true

    _ = try rig.events(rig.fixture.alphaToken, run: "Run_1-a", wait: 0.01)
    _ = try rig.events(rig.fixture.alphaToken, run: String(repeating: "z", count: 64), wait: 0.01)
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
    rig.changes.timesOutEveryPark = true
    _ = try rig.events(rig.fixture.alphaToken, run: "r1", wait: 0.01)
    _ = try rig.events(rig.fixture.alphaToken, run: "r2", wait: 0.01)

    #expect(throws: EventsError.tooManyFollowers, "the limit is two by default") {
      _ = try rig.events(rig.fixture.alphaToken, run: "r3", wait: 0.01)
    }
    _ = try rig.events(rig.fixture.alphaPeerToken, run: "r1", wait: 0.01)
    #expect(throws: EventsError.tooManyFollowers, "also for the first request, which waits 0") {
      _ = try rig.events(rig.fixture.alphaToken, run: "r3", wait: 0)
    }
    _ = try rig.events(rig.fixture.alphaToken, run: nil, wait: 0)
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
    // The park after the change runs out by order, not by the half second it asked for.
    rig.changes.orderTimeouts(1)
    try rig.mail(from: rig.fixture.alphaToken, to: rig.fixture.alphaPeer)
    let outcome = try await task.value.get()

    #expect(outcome.page.events.isEmpty, "the grant that opened the mail was gone when it came")
  }
}
