import CommunicationLineApplication
import CommunicationLineDomain
import Foundation
import Testing

@Suite(.timeLimit(.minutes(10))) struct ParkedWaiterSignalTests {
  @Test func test_waitForPark_returnsWhenACallerParks() async throws {
    let arrival = InProcessMailArrival()
    let fixture = try MessagingFixture(arrival: arrival)
    let waiter = Task {
      try await fixture.messages.waiting(token: fixture.alphaPeerToken, timeout: 900)
    }

    let parked = await offPool { arrival.waitForPark(upTo: hangGuard) { $0 >= 1 } }

    #expect(parked, "the park was announced")
    #expect(arrival.parkCount >= 1, "and counted")
    arrival.close()
    #expect(try await waiter.value == .timedOut, "closing ends the wait")
  }

  @Test func test_waitForPark_withNobodyParking_isFalse() async {
    let arrival = InProcessMailArrival()

    let parked = await offPool { arrival.waitForPark(upTo: 0.01) { $0 >= 1 } }

    #expect(!parked, "nothing parked, so the limit ran out")
  }
}
