import CommunicationLineDomain
import Foundation
import Testing

struct StartQuotaTests {
  private let agent = PrincipalID("a")
  private let other = PrincipalID("b")
  private let now = Date(timeIntervalSince1970: 1_000_000)
  private let limits = StartLimits(
    warmPerAgent: 2, warmGlobal: 3, coldPerAgent: 1, coldGlobal: 2, pair: 4, root: 6, depth: 3,
    budgetShort: 1000, budgetWeek: 2000, warmPrice: 50, coldPrice: 300, warmWindow: 100)

  private func past(
    _ who: PrincipalID, ago: TimeInterval, _ warmth: StartWarmth = .warm, cents: Int = 50
  ) -> PastStart {
    PastStart(agent: who, warmth: warmth, cents: cents, reservedAt: now.addingTimeInterval(-ago))
  }

  private func block(
    _ history: [PastStart], _ warmth: StartWarmth = .warm, with: StartLimits? = nil
  )
    -> StartBlock?
  {
    StartQuota.block(
      for: agent, warmth: warmth, history: history, limits: with ?? limits, now: now)
  }

  @Test func test_underEveryLimit_nothingBlocks() {
    #expect(block([past(agent, ago: 10), past(other, ago: 10)]) == nil, "one of two, two of three")
  }

  @Test func test_theAgentLimit_freesWhenItsOldestCountedStartLeavesTheWindow() {
    let history = [past(agent, ago: 100), past(agent, ago: 10)]

    #expect(
      block(history)
        == StartBlock(
          reason: .agentLimit, retryAt: now.addingTimeInterval(StartQuota.shortWindow - 100)))
  }

  @Test func test_theGlobalLimit_countsEveryAgent() {
    let history = [past(other, ago: 30), past(other, ago: 20), past(agent, ago: 10)]

    #expect(block(history)?.reason == .globalLimit, "three warm starts of two agents")
  }

  @Test func test_warmAndColdStarts_haveTheirOwnCounts() {
    let history = [past(agent, ago: 10, .cold), past(agent, ago: 10)]

    #expect(block(history) == nil, "one warm of two")
    #expect(block(history, .cold)?.reason == .agentLimit, "one cold of one")
  }

  @Test func test_aStartOutsideTheWindow_doesNotCount_andOneFromTheFutureDoes() {
    let old = StartQuota.shortWindow
    #expect(block([past(agent, ago: old), past(agent, ago: old + 1)]) == nil, "both left")
    #expect(
      block([past(agent, ago: -600), past(agent, ago: -600)])?.reason == .agentLimit,
      "a clock set back gives no room")
  }

  @Test func test_aLimitOfZero_admitsNothingAndTimeDoesNotHelp() {
    var none = limits
    none.warmPerAgent = 0
    #expect(block([], with: none) == StartBlock(reason: .agentLimit), "no retry")
    var broke = limits
    broke.budgetShort = 0
    broke.warmPrice = 0
    #expect(block([], with: broke) == StartBlock(reason: .budget), "a free start is not admitted")
  }

  @Test func test_theShortBudget_countsWhatWasReservedByEveryAgent() {
    let history = [past(other, ago: 200, cents: 700), past(other, ago: 100, cents: 280)]

    #expect(
      block(history)
        == StartBlock(
          reason: .budget, retryAt: now.addingTimeInterval(StartQuota.shortWindow - 200)),
      "980 and 50 pass 1000; the oldest leaving makes room")
    #expect(block([past(other, ago: 1, cents: 950)]) == nil, "exactly the budget is admitted")
  }

  @Test func test_theWeekBudget_holdsAfterTheShortWindowPassed() {
    let day: TimeInterval = 24 * 3600
    let history = [past(other, ago: 2 * day, cents: 1960)]

    #expect(
      block(history)
        == StartBlock(
          reason: .budget, retryAt: now.addingTimeInterval(StartQuota.weekWindow - 2 * day)))
    #expect(block([past(other, ago: StartQuota.weekWindow, cents: 1960)]) == nil, "a week ago")
  }

  @Test func test_aPriceAboveABudget_isNeverAdmitted() {
    var dear = limits
    dear.warmPrice = 1001

    #expect(block([], with: dear) == StartBlock(reason: .budget), "no moment helps")
  }

  @Test func test_warmth_needsAKnownEndOfATurnWithinTheWindow() {
    #expect(limits.warmth(turnEndedAt: nil, now: now) == .cold, "unknown")
    #expect(limits.warmth(turnEndedAt: now.addingTimeInterval(-100), now: now) == .warm, "at most")
    #expect(limits.warmth(turnEndedAt: now.addingTimeInterval(-101), now: now) == .cold, "older")
    #expect(limits.warmth(turnEndedAt: now.addingTimeInterval(1), now: now) == .cold, "not yet")
  }
}
