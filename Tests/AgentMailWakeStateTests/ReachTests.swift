import AgentMailWakeState
import Foundation
import Testing

struct ReachTests {
  private func compose(
    service: ServiceReach? = nil, waiter: Bool = false, beat: Bool = true, paused: Bool = false,
    seen: Bool = true
  ) -> ComposedReach {
    ComposedReach.compose(
      service: service, waiterParked: waiter, heartbeatFresh: beat, paused: paused, seen: seen)
  }

  @Test func test_aParkedWaiter_ofTheServiceOrOfTheFile_wakesTheAgent() {
    #expect(compose(service: .wakes).state == .wakes, "the service sees a waiter")
    #expect(compose(waiter: true).state == .wakes, "the waiter lock of a file agent is held")
    #expect(
      compose(service: ServiceReach.none, waiter: true, beat: false).state == .wakes,
      "a waiter beats everything below it")
  }

  @Test func test_aHookedTurn_deliversAtTheEndOfTheTurn() {
    #expect(compose(service: .turnEnd).state == .turnEnd, "the client shows mail at turn end")
    #expect(
      compose(service: .turnEnd, beat: false, paused: true, seen: false).state == .turnEnd,
      "whatever mail-wake does or does not do")
  }

  @Test func test_withNothingElse_theNotificationOfThePersonIsTheReach() {
    let notify = compose(service: ServiceReach.none)

    #expect(notify.state == .notify, "the person is told")
    #expect(notify.reason == nil, "nothing to explain")
  }

  @Test func test_aNotificationThatCannotComeIsNoReach_andSaysWhy() {
    let stale = compose(service: ServiceReach.none, beat: false)
    let paused = compose(service: ServiceReach.none, paused: true)
    let unseen = compose(service: ServiceReach.none, seen: false)

    #expect(stale.state == .none && stale.reason == "mail-wake is not running", "no beat")
    #expect(paused.state == .none && paused.reason == "notifications are paused", "paused")
    #expect(
      unseen.state == .none && unseen.reason == "no source of mail-wake sees this agent",
      "not watched")
  }

  @Test func test_anAgentWithNoServiceAnswer_isJudgedByTheFileAndTheNotifier() {
    #expect(compose(service: nil).state == .notify, "a file agent with a fresh beat")
    #expect(compose(service: nil, beat: false).state == .none, "and without one")
  }

  @Test func test_notifyIsNeverTheValueOfTheService() {
    #expect(ServiceReach(rawValue: "notify") == nil, "the service has no such value")
  }
}
