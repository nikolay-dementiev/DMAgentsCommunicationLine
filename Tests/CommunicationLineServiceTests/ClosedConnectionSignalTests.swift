import CommunicationLineService
import CommunicationLineWire
import Foundation
import Testing

@Suite(.timeLimit(.minutes(10))) struct ClosedConnectionSignalTests {
  @Test func test_waitForClosedConnections_returnsWhenAConnectionEnds() async throws {
    let folder = URL(
      fileURLWithPath: "/tmp/cl-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(storeFolder: folder)
    defer { host.stop() }
    let before = try #require(await offPool { host.closedCountWhenIdle(upTo: hangGuard) })

    let client = try UnixSocketClient.connect(path: host.socketPath)
    client.close()
    let ended = await offPool { host.waitForClosedConnections(before + 1, upTo: hangGuard) }
    let after = await offPool { host.closedCountWhenIdle(upTo: hangGuard) }
    let never = await offPool { host.waitForClosedConnections(before + 2, upTo: 0.01) }

    #expect(ended, "the end of the connection was announced")
    #expect(after == before + 1, "and counted once")
    #expect(!never, "no second connection ended, so the limit ran out")
  }
}
