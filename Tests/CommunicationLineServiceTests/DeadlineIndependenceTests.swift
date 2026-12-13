import CommunicationLineService
import CommunicationLineWire
import Foundation
import Testing

private func shortFolder() -> URL {
  URL(fileURLWithPath: "/tmp/cl-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
}

/// A runner whose shared dispatch pool is busy with blocked work must still see the service cut a
/// connection at its deadline: the deadlines must not wait for a free worker of that pool.
@Suite(.timeLimit(.minutes(10))) struct DeadlineIndependenceTests {
  /// Fills the shared pool with work items that block until the returned value is released.
  private final class PoolBlocker {
    private let release = DispatchSemaphore(value: 0)
    private let count: Int

    init(count: Int) async {
      self.count = count
      for _ in 0..<count {
        DispatchQueue.global().async { [release] in _ = release.wait(timeout: .now() + 3600) }
      }
      // Let the pool take the items up: a new timer cannot be served by a worker that is not free.
      try? await Task.sleep(for: .milliseconds(500))
    }

    func unblock() { for _ in 0..<count { release.signal() } }
  }

  @Test func test_aSilentConnection_isCutAtTheRequestDeadline_whileTheSharedPoolIsBlocked()
    async throws
  {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(
      storeFolder: folder, requestTimeout: 3600, requestDeadline: 0.5)
    defer { host.stop() }
    let blocker = await PoolBlocker(count: 400)
    defer { blocker.unblock() }
    let silent = try UnixSocketClient.connect(
      path: host.socketPath, deadline: Date().addingTimeInterval(hangGuard))
    defer { silent.close() }

    // Read on a thread of its own: the shared pool is busy. A service that could not cut the
    // connection would leave the read to end at its own deadline, with an error and no data.
    let read = await offPool { try? silent.read(upTo: 1) }

    #expect(read?.isEmpty == true, "the service closed the connection that had sent nothing")
  }
}
