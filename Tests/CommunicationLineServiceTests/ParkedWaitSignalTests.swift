import CommunicationLineService
import CommunicationLineWire
import Foundation
import Testing

@Suite(.timeLimit(.minutes(10))) struct ParkedWaitSignalTests {
  private func field(_ name: String, of response: WireResponse) throws -> String {
    guard case .object(let fields)? = response.result, case .string(let value)? = fields[name]
    else { throw POSIXError(.EIO) }
    return value
  }

  @Test func test_waitForParkedWaits_returnsWhenAWaitHasParked() async throws {
    let folder = URL(
      fileURLWithPath: "/tmp/cl-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(storeFolder: folder)
    defer { host.stop() }
    func ask(
      _ operation: String, token: String? = nil, _ arguments: [String: WireValue] = [:]
    ) throws -> WireResponse {
      try SocketExchange.call(
        socketPath: host.socketPath,
        request: WireRequest(token: token, operation: operation, arguments: arguments),
        maximumFrame: host.frameMaximum)
    }
    let owner = try field("token", of: try ask("owner.credential"))
    let agent = try field(
      "id",
      of: try ask(
        "principal.create", token: owner,
        ["family": .string("f"), "role": .string("agent"), "name": .string("a")]))
    let token = try field(
      "token", of: try ask("credential.issue", token: owner, ["principal": .string(agent)]))
    let none = await offPool { host.waitForParkedWaits(1, upTo: 0.01) }

    let client = try UnixSocketClient.connect(path: host.socketPath)
    defer { client.close() }
    let request = WireRequest(
      token: token, operation: "wait", arguments: ["timeout": .integer(900)])
    try FrameCodec(maximumSize: host.frameMaximum).writeFrame(
      try WireCoding.encode(request), to: client)
    let parked = await offPool { host.waitForParkedWaits(1, upTo: hangGuard) }

    #expect(!none, "nothing had parked, so the limit ran out")
    #expect(parked, "the parked wait was announced")
  }
}
