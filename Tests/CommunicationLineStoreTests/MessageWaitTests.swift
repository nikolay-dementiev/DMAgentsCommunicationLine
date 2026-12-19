import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Dispatch
import Foundation
import Testing

/// Runs `wait` on another thread and keeps its result.
private final class BackgroundWait: @unchecked Sendable {
  private let finished = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var outcome: Result<WaitResult, Error>?

  init(
    _ messages: MessageService, token: CredentialToken, timeout: TimeInterval,
    cancellation: WaitCancellation? = nil
  ) {
    nonisolated(unsafe) let messages = messages
    Thread.detachNewThread { [self] in
      let result = Result {
        try messages.wait(token: token, timeout: timeout, cancellation: cancellation)
      }
      lock.withLock { outcome = result }
      finished.signal()
    }
  }

  /// The result, once the wait has ended.
  func result() async throws -> WaitResult? {
    guard await signalled(finished) else { return nil }
    return try lock.withLock { try #require(outcome) }.get()
  }
}

@Suite(.timeLimit(.minutes(10))) struct MessageWaitTests {
  @Test func test_wait_withPendingMail_returnsAtOnceWithoutParking() async throws {
    let fixture = try MessagingFixture()
    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)

    let result = try await fixture.messages.waiting(token: fixture.alphaPeerToken, timeout: 30)

    #expect(result == .mail, "pending mail is returned")
    #expect(fixture.recorder.waitTimeouts.isEmpty, "the caller did not park")
  }

  @Test func test_wait_withoutMail_timesOutWithADistinctResult() async throws {
    let arrival = InProcessMailArrival()
    let fixture = try MessagingFixture(arrival: arrival)

    let result = try await fixture.messages.waiting(token: fixture.alphaPeerToken, timeout: 0.05)

    #expect(result == .timedOut, "nothing arrived")
    #expect(arrival.parkedWaiterCount == 0, "the waiter is gone after the timeout")
  }

  @Test func test_wait_whenCancelled_endsAtOnceAndGivesItsPlaceBack() async throws {
    let arrival = ResultRecordingArrival()
    let fixture = try MessagingFixture(arrival: arrival)
    let cancellation = WaitCancellation()
    let waiter = BackgroundWait(
      fixture.messages, token: fixture.alphaPeerToken, timeout: 900, cancellation: cancellation)
    try await fixture.waitUntilParked()
    #expect(fixture.waitQuota.activeCount == 1, "the parked wait holds a place")

    cancellation.cancel()

    #expect(
      try await waiter.result() == .timedOut, "cancelling ends the wait long before its time is up")
    #expect(arrival.base.parkedWaiterCount == 0, "it is no longer parked")
    #expect(fixture.waitQuota.activeCount == 0, "its place in the quota is free again")
    #expect(arrival.results.contains(.signalled), "the cancellation woke the park, not the clock")
  }

  @Test func test_wait_cancelledBeforeItStarted_doesNotPark() async throws {
    let arrival = InProcessMailArrival()
    let fixture = try MessagingFixture(arrival: arrival)
    let cancellation = WaitCancellation()
    cancellation.cancel()

    let result = try await fixture.messages.waiting(
      token: fixture.alphaPeerToken, timeout: 900, cancellation: cancellation)

    #expect(result == .timedOut, "a cancellation that came first is honoured")
    #expect(fixture.waitQuota.activeCount == 0, "no place was taken")
  }

  @Test func test_wait_wakesWhenMailIsSentToTheWaiter() async throws {
    let arrival = ResultRecordingArrival()
    let fixture = try MessagingFixture(arrival: arrival)
    let waiter = BackgroundWait(fixture.messages, token: fixture.alphaPeerToken, timeout: 900)
    try await fixture.waitUntilParked()

    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)

    #expect(try await waiter.result() == .mail, "the waiter woke with mail")
    #expect(arrival.results.contains(.signalled), "the signal of the mail woke it, not the clock")
  }

  @Test func test_wait_doesNotWakeForMailSentToSomeoneElse() async throws {
    let arrival = InProcessMailArrival()
    let fixture = try MessagingFixture(arrival: arrival)
    let waiter = BackgroundWait(fixture.messages, token: fixture.alphaPeerToken, timeout: 900)
    try await fixture.waitUntilParked()

    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaHead)
    arrival.close()

    #expect(try await waiter.result() == .timedOut, "mail for somebody else is not the waiter's")
  }

  @Test func test_wait_defaultsToTheCatalogWaitAndIsCappedByIt() async throws {
    let fixture = try MessagingFixture()

    _ = try await fixture.messages.waiting(token: fixture.alphaPeerToken, timeout: nil)
    _ = try fixture.settings.change(
      SettingAddress(key: "messaging.wait", scope: .global, subject: nil), to: .integer(60),
      ownerToken: fixture.owner)
    _ = try await fixture.messages.waiting(token: fixture.alphaPeerToken, timeout: 3600)
    _ = try await fixture.messages.waiting(token: fixture.alphaPeerToken, timeout: 5)

    // A park is cut into slices of messaging.wait_recheck, so the time of each call is the sum.
    let parked: TimeInterval = fixture.recorder.waitTimeouts.reduce(0) { $0 + $1 }
    let expected: TimeInterval = 965
    #expect(parked == expected, "default, capped, shorter request kept")
  }

  @Test func test_wait_zeroCatalogWait_neverParks() async throws {
    let fixture = try MessagingFixture()
    _ = try fixture.settings.change(
      SettingAddress(key: "messaging.wait", scope: .global, subject: nil), to: .integer(0),
      ownerToken: fixture.owner)

    let result = try await fixture.messages.waiting(token: fixture.alphaPeerToken, timeout: 30)

    #expect(result == .timedOut, "no mail and no parking")
    #expect(fixture.recorder.waitTimeouts.isEmpty, "parked waits are disabled")
  }

  @Test func test_wait_ownerToken_isRefused() async throws {
    let fixture = try MessagingFixture()

    await #expect(throws: IdentityError.principalCredentialRequired) {
      _ = try await fixture.messages.waiting(token: fixture.owner, timeout: 1)
    }
  }

  @Test func test_send_signalsOnlyAfterTheMailIsCommitted() throws {
    let fixture = try MessagingFixture()
    nonisolated(unsafe) var committedAtSignal: [Int] = []
    fixture.recorder.onSignal = {
      committedAtSignal.append((try? fixture.count("deliveries")) ?? -1)
    }

    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)

    #expect(committedAtSignal == [1], "a waiter woken by the signal finds the delivery")
  }

  // MARK: - The in-process arrival on its own

  @Test func test_arrival_signalForSomeoneElse_doesNotWakeAWaiter() async {
    let arrival = InProcessMailArrival()
    let waiting = PrincipalID("waiting")
    let ticket = arrival.ticket(for: waiting)
    nonisolated(unsafe) var result: ArrivalResult?
    let ended = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      result = arrival.wait(for: waiting, since: ticket, timeout: 3600)
      ended.signal()
    }
    let parked = await offPool { arrival.waitForPark(upTo: hangGuard) { $0 >= 1 } }

    arrival.signal(recipients: [PrincipalID("someone-else")])
    // Closing ends the park: a waiter that the signal had named would report it.
    arrival.close()

    #expect(parked, "it was parked when the signal came")
    #expect(await signalled(ended), "the park ended")
    #expect(result == .timedOut, "only a signal naming the waiter wakes it")
  }

  @Test func test_arrival_signalForTheWaiter_wakesIt() async {
    let arrival = InProcessMailArrival()
    let waiting = PrincipalID("waiting")
    let ticket = arrival.ticket(for: waiting)
    let woken = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      // Far longer than the hang guard: only the signal can end this park in time.
      _ = arrival.wait(for: waiting, since: ticket, timeout: 3600)
      woken.signal()
    }
    let parked = await offPool { arrival.waitForPark(upTo: hangGuard) { $0 >= 1 } }

    arrival.signal(recipients: [waiting])

    #expect(parked, "it was parked when the signal came")
    #expect(await signalled(woken), "the signal woke it")
  }

  @Test func test_arrival_signalBetweenTheTicketAndTheWait_isNotLost() async {
    let arrival = InProcessMailArrival()
    let waiting = PrincipalID("waiting")
    let ticket = arrival.ticket(for: waiting)

    arrival.signal(recipients: [waiting])
    let result = await offPool {
      arrival.wait(for: waiting, since: ticket, timeout: hangGuard)
    }

    #expect(result == .signalled, "a signal after the ticket is reported")
    #expect(arrival.parkCount == 0, "and it returns without parking")
  }

  // MARK: - A wake that finds nothing

  /// Returns the scripted results in order, then `.timedOut`, and records every timeout it was given.
  private final class ScriptedArrival: MailArrival {
    private var script: [ArrivalResult]
    private(set) var timeouts: [TimeInterval] = []

    init(_ script: [ArrivalResult]) { self.script = script }

    func ticket(for recipient: PrincipalID) -> ArrivalTicket { ArrivalTicket(value: 0) }
    func signal(recipients: Set<PrincipalID>) {}

    func wait(for recipient: PrincipalID, since ticket: ArrivalTicket, timeout: TimeInterval)
      -> ArrivalResult
    {
      timeouts.append(timeout)
      return script.isEmpty ? .timedOut : script.removeFirst()
    }
  }

  @Test func test_wait_aSignalThatFindsNothingPending_keepsWaitingForTheRestOfTheTime() async throws
  {
    let arrival = ScriptedArrival([.signalled])
    let fixture = try MessagingFixture(arrival: arrival)

    let result = try await fixture.messages.waiting(token: fixture.alphaPeerToken, timeout: 30)

    #expect(result == .timedOut, "a wake with an empty inbox is not mail")
    let rest: TimeInterval = arrival.timeouts.dropFirst().reduce(0) { $0 + $1 }
    #expect(rest == 30, "it parked again for the time that was left, in slices")
    #expect(
      arrival.timeouts.allSatisfy { $0 <= 5 }, "no slice is longer than messaging.wait_recheck")
  }
}
