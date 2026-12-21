import CommunicationLineApplication
import CommunicationLineDomain
import Foundation
import Testing

@Suite(.timeLimit(.minutes(10))) struct ChangeSignalTests {
  @Test func test_wait_afterASignalSinceItsTicket_returnsAtOnce() {
    let changes = InProcessChangeSignal()
    let ticket = changes.ticket()

    changes.signal()

    #expect(
      changes.wait(since: ticket, timeout: hangGuard, cancellation: nil) == .signalled,
      "a change between the read and the park is not missed")
  }

  @Test func test_wait_withNoSignal_endsWhenItsTimeRunsOut() {
    let changes = InProcessChangeSignal()

    let result = changes.wait(since: changes.ticket(), timeout: 0.01, cancellation: nil)

    #expect(result == .timedOut, "nothing changed")
  }

  @Test func test_wait_parksUntilASignalArrives() async {
    let changes = InProcessChangeSignal()
    let ticket = changes.ticket()
    let waiter = Task {
      await offPool { changes.wait(since: ticket, timeout: hangGuard, cancellation: nil) }
    }

    let parked = await offPool { changes.waitForPark(upTo: hangGuard) { $0 == 1 } }
    changes.signal()

    #expect(parked, "the wait parked")
    #expect(await waiter.value == .signalled, "the signal woke it")
  }

  @Test func test_cancel_endsOnlyTheWaitThatHoldsTheToken() async {
    let changes = InProcessChangeSignal()
    let ticket = changes.ticket()
    let cancelled = WaitCancellation()
    let first = Task {
      await offPool { changes.wait(since: ticket, timeout: hangGuard, cancellation: cancelled) }
    }
    let second = Task {
      await offPool { changes.wait(since: ticket, timeout: hangGuard, cancellation: nil) }
    }
    _ = await offPool { changes.waitForPark(upTo: hangGuard) { $0 == 2 } }

    cancelled.cancel()
    let firstResult = await first.value
    let stillParked = await offPool { changes.waitForPark(upTo: hangGuard) { $0 == 1 } }
    changes.signal()

    #expect(firstResult == .timedOut, "the cancelled wait ended")
    #expect(stillParked, "the other wait stayed parked")
    #expect(await second.value == .signalled, "and a signal still reaches it")
  }

  @Test func test_cancel_beforeTheWaitParks_endsItAtOnce() {
    let changes = InProcessChangeSignal()
    let cancelled = WaitCancellation()
    cancelled.cancel()

    let result = changes.wait(
      since: changes.ticket(), timeout: hangGuard, cancellation: cancelled)

    #expect(result == .timedOut, "a cancellation that came first is remembered")
  }

  @Test func test_close_endsEveryParkedWait_andLaterWaitsReturnAtOnce() async {
    let changes = InProcessChangeSignal()
    let ticket = changes.ticket()
    let waiter = Task {
      await offPool { changes.wait(since: ticket, timeout: hangGuard, cancellation: nil) }
    }
    _ = await offPool { changes.waitForPark(upTo: hangGuard) { $0 == 1 } }

    changes.close()

    #expect(await waiter.value == .timedOut, "the parked wait ended")
    #expect(
      changes.wait(since: changes.ticket(), timeout: hangGuard, cancellation: nil) == .timedOut,
      "a wait after the close does not park")
  }

  // MARK: - The decorator of the message store

  private final class CountingSignal: ChangeSignal, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var signals: Int { lock.withLock { count } }
    func ticket() -> ArrivalTicket { ArrivalTicket(value: 0) }
    func signal() { lock.withLock { count += 1 } }
    func wait(since ticket: ArrivalTicket, timeout: TimeInterval, cancellation: WaitCancellation?)
      -> ArrivalResult
    { .timedOut }
  }

  private func outgoing(_ number: Int, from sender: Principal, to recipient: Principal)
    -> OutgoingMessage
  {
    OutgoingMessage(
      id: MessageID("x\(number)"), mailID: MailID(stored: "mail-x\(number)"), sender: sender.id,
      recipients: [recipient.id], subject: "s", body: "b",
      createdAt: Date(timeIntervalSince1970: 1_800_000_000))
  }

  @Test func test_send_signalsAfterTheMessageIsStored_andNotWhenItIsRefused() throws {
    let fixture = try MessagingFixture()
    let counting = CountingSignal()
    let store = SignallingMessageStore(base: fixture.store, changes: counting)
    struct Refused: Error {}

    #expect(throws: Refused.self, "the refusal of the policy reaches the caller") {
      try store.send(outgoing(1, from: fixture.alpha, to: fixture.alphaPeer)) { _ in
        throw Refused()
      }
    }
    let afterRefusal = counting.signals
    try store.send(outgoing(2, from: fixture.alpha, to: fixture.alphaPeer)) { _ in }

    #expect(afterRefusal == 0, "nothing was stored, so nothing changed")
    #expect(counting.signals == 1, "a stored message signals once")
  }

  @Test func test_acknowledge_signalsOnlyWhenADeliveryChanged() throws {
    let fixture = try MessagingFixture()
    let counting = CountingSignal()
    let store = SignallingMessageStore(base: fixture.store, changes: counting)
    try store.send(outgoing(1, from: fixture.alpha, to: fixture.alphaPeer)) { _ in }
    let afterSend = counting.signals
    let now = Date(timeIntervalSince1970: 1_800_000_001)

    let first = try store.acknowledge(
      messageID: MessageID("x1"), recipient: fixture.alphaPeer.id, at: now)
    let afterFirst = counting.signals
    let again = try store.acknowledge(
      messageID: MessageID("x1"), recipient: fixture.alphaPeer.id, at: now)
    let stranger = try store.acknowledge(
      messageID: MessageID("x1"), recipient: fixture.beta.id, at: now)

    #expect(first == .acknowledged && again == .alreadyAcknowledged, "the outcomes pass through")
    #expect(stranger == .notRecipient, "also a caller that has no delivery")
    #expect(afterFirst == afterSend + 1, "the acknowledgement signals")
    #expect(counting.signals == afterFirst, "a repeat and a stranger change nothing")
  }
}
