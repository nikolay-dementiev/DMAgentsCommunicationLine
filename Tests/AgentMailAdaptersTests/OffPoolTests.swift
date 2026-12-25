import AgentMailTestSupport
import Foundation
import Testing

/// The harness waits on child processes and polls files. Done on a thread of the concurrency pool,
/// that blocks the pool: on a runner with few cores every timer in the process, and so every
/// deadline a test measures, waits behind it.
struct OffPoolTests {
  private static func currentQueueLabel() -> String {
    String(cString: __dispatch_queue_get_label(nil))
  }

  @Test func test_blockingWork_runsOffTheConcurrencyPool() async throws {
    let inCaller = Self.currentQueueLabel()
    let inWork = try await OffPool.run { Self.currentQueueLabel() }

    #expect(
      inCaller.contains("cooperative"),
      "the control: a test body runs on the concurrency pool, queue \(inCaller)")
    #expect(
      !inWork.contains("cooperative"), "the blocking work must not run on the pool, queue \(inWork)"
    )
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

  /// On a thread that lost the task of the test, a failed expectation is recorded for no test,
  /// and the test that started the work reads as passed.
  @Test func test_whatTheWorkRecords_belongsToTheTestThatStartedIt() async throws {
    let blocking = await OffPool.blocking { Test.current?.name }
    let running = try await OffPool.run { Test.current?.name }

    #expect(blocking != nil, "work that cannot fail knows which test runs it")
    #expect(running != nil, "work that can fail knows it too")
  }
}
