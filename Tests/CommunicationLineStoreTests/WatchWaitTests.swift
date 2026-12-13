import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// A watch wakes on mail like any wait, but it is not the agent listening: nothing starts a turn
/// when it ends.
@Suite(.timeLimit(.minutes(10))) struct WatchWaitTests {
  private func set(_ fixture: MessagingFixture, _ key: String, to value: Int64) throws {
    _ = try fixture.settings.change(
      SettingAddress(key: key, scope: .global, subject: nil), to: .integer(value),
      ownerToken: fixture.owner)
  }

  /// Parks `token` on a thread of its own; returns once the quota counts the place.
  @discardableResult
  private func park(_ fixture: MessagingFixture, token: CredentialToken, watch: Bool)
    async throws
    -> (cancellation: WaitCancellation, result: WaitOutcomeBox, ended: DispatchSemaphore)
  {
    nonisolated(unsafe) let messages = fixture.messages
    let cancellation = WaitCancellation()
    let outcome = WaitOutcomeBox()
    let ended = DispatchSemaphore(value: 0)
    let before = fixture.waitQuota.activeCount
    Thread.detachNewThread {
      outcome.set(
        try? messages.wait(token: token, timeout: 900, watch: watch, cancellation: cancellation))
      ended.signal()
    }
    let quota = fixture.waitQuota
    try await fixture.waitUntilParked { _ in quota.activeCount != before }
    return (cancellation, outcome, ended)
  }

  @Test func test_aWatch_isNotListening_andIsShownAsWatching() async throws {
    let fixture = try MessagingFixture(arrival: InProcessMailArrival())
    let watch = try await park(fixture, token: fixture.alphaPeerToken, watch: true)
    defer { watch.cancellation.cancel() }
    let id = fixture.alphaPeer.id

    #expect(fixture.waitQuota.listeningSince(id) == nil, "not listening")
    #expect(fixture.waitQuota.listeningPrincipals().isEmpty, "nobody is listening")
    #expect(fixture.waitQuota.watchedSince(id) == fixture.clock.now(), "watched since it began")
  }

  @Test func test_aListeningWait_isNotAWatch() async throws {
    let fixture = try MessagingFixture(arrival: InProcessMailArrival())
    let waiting = try await park(fixture, token: fixture.alphaPeerToken, watch: false)
    defer { waiting.cancellation.cancel() }

    #expect(fixture.waitQuota.watchedSince(fixture.alphaPeer.id) == nil)
  }

  @Test func test_aWatch_wakesOnNewMail() async throws {
    let arrival = ResultRecordingArrival()
    let fixture = try MessagingFixture(arrival: arrival)
    // The longest slice: a watch that ends without a signal would end by running out of it.
    try set(fixture, "messaging.wait_recheck", to: 60)
    let watch = try await park(fixture, token: fixture.alphaPeerToken, watch: true)
    defer { watch.cancellation.cancel() }

    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)

    let woke = await signalled(watch.ended)
    #expect(woke && watch.result.value == .mail, "mail ends the watch")
    #expect(arrival.results.contains(.signalled), "the signal of the mail woke it, not the clock")
    #expect(fixture.waitQuota.watchedSince(fixture.alphaPeer.id) == nil, "its place is free")
  }

  @Test func test_oneWatchPerPrincipal_besideTheWaitsItsSettingAllows() async throws {
    let fixture = try MessagingFixture(arrival: InProcessMailArrival())
    try set(fixture, "limits.waits.principal", to: 1)
    let waiting = try await park(fixture, token: fixture.alphaPeerToken, watch: false)
    defer { waiting.cancellation.cancel() }
    let watch = try await park(fixture, token: fixture.alphaPeerToken, watch: true)
    defer { watch.cancellation.cancel() }
    nonisolated(unsafe) let messages = fixture.messages
    let token = fixture.alphaPeerToken

    await #expect(throws: MessagingError.tooManyWaiters, "a second watch") {
      try await offPool { _ = try messages.wait(token: token, timeout: 1, watch: true) }
    }
    #expect(fixture.waitQuota.activeCount == 2, "one wait and one watch")
  }

  @Test func test_aWatch_takesAPlaceOfTheGlobalLimit() async throws {
    let fixture = try MessagingFixture(arrival: InProcessMailArrival())
    try set(fixture, "limits.waits.global", to: 1)
    let watch = try await park(fixture, token: fixture.alphaPeerToken, watch: true)
    defer { watch.cancellation.cancel() }

    await #expect(throws: MessagingError.tooManyWaiters) {
      _ = try await fixture.messages.waiting(token: fixture.alphaToken, timeout: 1)
    }
  }
}

final class WaitOutcomeBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: WaitResult?

  var value: WaitResult? { lock.withLock { stored } }

  func set(_ result: WaitResult?) { lock.withLock { stored = result } }
}
