import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

@Suite(.timeLimit(.minutes(10))) struct ListeningStateTests {
  /// Parks `token` in a wait on another thread; returns once the quota counts one more place.
  ///
  /// The wait lasts `seconds` or until the returned token is cancelled, so what a
  /// test asserts while it is parked never depends on how fast the test gets back to run. The
  /// default is longer than any step a test moves the fixture clock by: a wait whose time has run
  /// out on that clock ends at its next look, which is the race this value closes.
  @discardableResult
  private func park(
    _ fixture: MessagingFixture, token: CredentialToken, seconds: TimeInterval = 900
  ) async throws -> (cancellation: WaitCancellation, ended: DispatchSemaphore) {
    nonisolated(unsafe) let messages = fixture.messages
    let cancellation = WaitCancellation()
    let ended = DispatchSemaphore(value: 0)
    let before = fixture.waitQuota.activeCount
    Thread.detachNewThread {
      _ = try? messages.wait(token: token, timeout: seconds, cancellation: cancellation)
      ended.signal()
    }
    let quota = fixture.waitQuota
    try await fixture.waitUntilParked { _ in quota.activeCount != before }
    return (cancellation, ended)
  }

  @Test func test_aParkedWait_makesItsPrincipalListening_sinceTheTimeItStarted() async throws {
    let fixture = try MessagingFixture(arrival: InProcessMailArrival())
    let parked = try await park(fixture, token: fixture.alphaPeerToken)
    defer { parked.cancellation.cancel() }

    #expect(
      fixture.waitQuota.listeningSince(fixture.alphaPeer.id) == fixture.clock.now(),
      "the principal that waits is listening, since the instant the wait started")
    #expect(
      fixture.waitQuota.listeningSince(fixture.alpha.id) == nil,
      "a principal that does not wait is not listening")
    #expect(
      fixture.waitQuota.listeningPrincipals() == [fixture.alphaPeer.id],
      "exactly the waiting principal is listed")
  }

  @Test func test_whenTheWaitEnds_thePrincipalIsNoLongerListening() async throws {
    let fixture = try MessagingFixture(arrival: InProcessMailArrival())
    nonisolated(unsafe) let messages = fixture.messages
    let token = fixture.alphaPeerToken
    try await offPool { _ = try messages.wait(token: token, timeout: 0.3) }

    #expect(
      fixture.waitQuota.listeningSince(fixture.alphaPeer.id) == nil,
      "an ended wait does not leave the principal listening")
    #expect(fixture.waitQuota.listeningPrincipals().isEmpty, "nobody is listening")
  }

  @Test func test_withTwoWaits_listeningSinceIsTheOldestOne_andMovesToTheNextWhenItEnds()
    async throws
  {
    let fixture = try MessagingFixture(arrival: InProcessMailArrival())
    _ = try fixture.settings.change(
      SettingAddress(key: "limits.waits.principal", scope: .global, subject: nil),
      to: .integer(2), ownerToken: fixture.owner)
    let first = fixture.clock.now()
    let oldest = try await park(fixture, token: fixture.alphaPeerToken)
    fixture.clock.instant = first.addingTimeInterval(60)
    let youngest = try await park(fixture, token: fixture.alphaPeerToken)
    defer { youngest.cancellation.cancel() }

    #expect(
      fixture.waitQuota.listeningSince(fixture.alphaPeer.id) == first,
      "the oldest parked wait decides the time")

    oldest.cancellation.cancel()
    try #require(await signalled(oldest.ended), "the first wait ended")
    #expect(
      fixture.waitQuota.listeningSince(fixture.alphaPeer.id) == first.addingTimeInterval(60),
      "when the oldest wait ends, the younger one decides")
  }
}
