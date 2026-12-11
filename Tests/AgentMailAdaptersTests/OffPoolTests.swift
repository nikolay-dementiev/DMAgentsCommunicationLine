import AgentMailTestSupport
import Foundation
import Testing

/// The harness waits on child processes and polls files. Done on a thread of the concurrency pool,
/// that blocks the pool: on a runner with few cores every timer in the process, and so every
/// deadline a test measures, waits behind it.
struct OffPoolTests {
  /// The longest gap between two ticks of a 20 ms timer while `blockers` blocking jobs run.
  private func longestGap(blockers: Int, blockFor microseconds: UInt32) async throws -> Duration {
    let ticker = Task { () -> Duration in
      var worst = Duration.zero
      var last = ContinuousClock.now
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(20))
        let now = ContinuousClock.now
        worst = max(worst, now - last)
        last = now
      }
      return worst
    }
    try await Task.sleep(for: .milliseconds(100))
    try await withThrowingTaskGroup(of: Void.self) { group in
      for _ in 0..<blockers {
        group.addTask { try await OffPool.run { usleep(microseconds) } }
      }
      try await group.waitForAll()
    }
    ticker.cancel()
    return await ticker.value
  }

  @Test func test_blockingJobsRunOffThePool_aTimerKeepsTickingWhileMoreJobsThanCoresBlock()
    async throws
  {
    let blockers = ProcessInfo.processInfo.activeProcessorCount + 2
    let gap = try await longestGap(blockers: blockers, blockFor: 600_000)

    #expect(gap < .milliseconds(300), "the timer was starved for \(gap) by \(blockers) jobs")
  }

  @Test func test_offPoolRun_returnsTheValueOfTheWork() async throws {
    let value = try await OffPool.run { 6 * 7 }

    #expect(value == 42, "the result of the work comes back to the caller")
  }

  @Test func test_offPoolRun_rethrowsTheErrorOfTheWork() async {
    struct Boom: Error {}

    await #expect(throws: Boom.self, "an error of the work reaches the caller") {
      try await OffPool.run { throw Boom() }
    }
  }
}
