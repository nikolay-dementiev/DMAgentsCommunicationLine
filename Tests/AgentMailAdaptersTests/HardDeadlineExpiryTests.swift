import AgentMailAdapters
import AgentMailTestSupport
import Foundation
import Testing

@Suite(.timeLimit(.minutes(10))) struct HardDeadlineExpiryTests {
  /// The kill waits on a lock that a spawn may hold: the program has to end all the same.
  @Test func test_expire_endsAlthoughTheKillNeverReturns() async {
    let release = DispatchSemaphore(value: 0)
    let ended = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      HardDeadline.expire(
        fallback: .milliseconds(100), kill: { _ = release.wait(timeout: .now() + 3600) },
        record: {}, end: { ended.signal() })
    }

    let inTime = await OffPool.blocking { ended.wait(timeout: .now() + hangGuard) == .success }

    release.signal()
    #expect(inTime, "ended by the fallback")
  }
}
