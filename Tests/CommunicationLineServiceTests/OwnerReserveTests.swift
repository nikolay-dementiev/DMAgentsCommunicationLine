import CommunicationLineService
import CommunicationLineWire
import Foundation
import Testing

private func shortFolder() -> URL {
  URL(fileURLWithPath: "/tmp/cl-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
}

@Suite(.timeLimit(.minutes(10))) struct OwnerReserveTests {
  private func ask(
    _ host: ServiceHost, _ operation: String, token: String? = nil,
    _ arguments: [String: WireValue] = [:]
  ) throws -> WireResponse {
    try SocketExchange.call(
      socketPath: host.socketPath,
      request: WireRequest(token: token, operation: operation, arguments: arguments),
      maximumFrame: host.frameMaximum)
  }

  private func field(_ name: String, of response: WireResponse) throws -> String {
    guard case .object(let fields)? = response.result, case .string(let value)? = fields[name]
    else { throw POSIXError(.EIO) }
    return value
  }

  /// A new agent: its principal id and its token.
  private func agent(on host: ServiceHost, owner: String, name: String) throws -> (
    id: String, token: String
  ) {
    let created = try ask(
      host, "principal.create", token: owner,
      ["family": .string("f"), "role": .string("agent"), "name": .string(name)])
    let id = try field("id", of: created)
    let issued = try ask(host, "credential.issue", token: owner, ["principal": .string(id)])
    return (id, try field("token", of: issued))
  }

  /// Sends a wait over a raw connection and returns the connection, without reading the answer.
  private func park(_ host: ServiceHost, token: String) throws -> FileDescriptorStream {
    let client = try UnixSocketClient.connect(path: host.socketPath)
    let request = WireRequest(
      token: token, operation: "wait", arguments: ["timeout": .integer(900)])
    try FrameCodec(maximumSize: host.frameMaximum).writeFrame(
      try WireCoding.encode(request), to: client)
    return client
  }

  @Test func test_agentsParkedUpToTheUnreservedSlots_leaveTheOwnerAnswered() async throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(
      storeFolder: folder, requestTimeout: 3600, connectionLimit: 4, ownerReserve: 2,
      requestDeadline: 3600, classificationDeadline: 3600)
    defer { host.stop() }
    let owner = try field("token", of: try ask(host, "owner.credential"))
    let first = try agent(on: host, owner: owner, name: "a")
    let second = try agent(on: host, owner: owner, name: "b")
    let third = try agent(on: host, owner: owner, name: "c")
    let fourth = try agent(on: host, owner: owner, name: "d")
    // Every agent tries to park; only the unreserved slots can be taken.
    let parked = try [first, second, third, fourth].map { try park(host, token: $0.token) }
    defer { parked.forEach { $0.close() } }
    #expect(
      await host.waitUntilParked(count: 2),
      "the two unreserved slots hold a wait")

    let refused = try await offPool {
      try ask(host, "wait", token: first.token, ["timeout": .integer(1)])
    }
    let health = try ask(host, "health", token: owner)

    #expect(
      refused.failure?.code == .tooManyConnections,
      "an agent past the unreserved slots is refused with its own error")
    #expect(health.isSuccess, "the owner still gets in while agents hold every other slot")
  }

  @Test func test_anAgentsReport_neverTakesAReservePlace() async throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(
      storeFolder: folder, requestTimeout: 3600, connectionLimit: 3, ownerReserve: 2,
      requestDeadline: 3600,
      classificationDeadline: 3600)
    defer { host.stop() }
    let owner = try field("token", of: try ask(host, "owner.credential"))
    let agents = try ["a", "b"].map { try agent(on: host, owner: owner, name: $0) }
    let parked = try park(host, token: agents[0].token)
    defer { parked.close() }
    #expect(await host.waitUntilParked(count: 1), "the agent place is taken")

    let report = try await offPool {
      try ask(host, "presence.report", token: agents[1].token)
    }

    #expect(report.failure?.code == .tooManyConnections, "an agent's request, not the owner's")
  }

  @Test func test_withFourPlacesAndAReserveOfTwo_exactlyTwoAgentWaitsPark() async throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(
      storeFolder: folder, requestTimeout: 3600, connectionLimit: 4, ownerReserve: 2,
      requestDeadline: 3600, classificationDeadline: 3600)
    defer { host.stop() }
    let owner = try field("token", of: try ask(host, "owner.credential"))
    let agents = try ["a", "b", "c", "d"].map { try agent(on: host, owner: owner, name: $0) }
    let parked = try agents.prefix(2).map { try park(host, token: $0.token) }
    defer { parked.forEach { $0.close() } }
    #expect(
      await host.waitUntilParked(count: 2), "the two agent places hold a wait")

    // The third and the fourth agent find no place: each is answered, none parks. The client
    // deadline only keeps a service that parks them from hanging the test.
    let codec = FrameCodec(maximumSize: host.frameMaximum)
    var answers: [WireResponse?] = []
    for extra in agents.suffix(2) {
      let client = try UnixSocketClient.connect(
        path: host.socketPath, deadline: Date().addingTimeInterval(hangGuard))
      defer { client.close() }
      let request = WireRequest(
        token: extra.token, operation: "wait", arguments: ["timeout": .integer(900)])
      try codec.writeFrame(try WireCoding.encode(request), to: client)
      let frame = try? codec.readFrame(from: client)
      answers.append(frame.flatMap { try? WireCoding.decodeResponse($0) })
    }
    let health = try ask(host, "health", token: owner)

    #expect(
      answers.map { $0?.failure?.code } == [.tooManyConnections, .tooManyConnections],
      "the third and the fourth agent are each answered too_many_connections")
    #expect(health.isSuccess, "the owner still gets in")
  }

  @Test func test_anObserver_readsHealthPastTheAgentShare_andNeverParks() async throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(
      storeFolder: folder, requestTimeout: 3600, connectionLimit: 4, ownerReserve: 2,
      requestDeadline: 3600, classificationDeadline: 3600)
    defer { host.stop() }
    let owner = try field("token", of: try ask(host, "owner.credential"))
    let observer = try field("token", of: try ask(host, "observer.issue", token: owner))
    let agents = try ["a", "b"].map { try agent(on: host, owner: owner, name: $0) }
    let parked = try agents.map { try park(host, token: $0.token) }
    defer { parked.forEach { $0.close() } }
    #expect(
      await host.waitUntilParked(count: 2), "the agents hold every agent place")

    let reads = try (0..<8).map { _ in try ask(host, "health", token: observer) }
    let attempt = try SocketExchange.call(
      socketPath: host.socketPath,
      request: WireRequest(
        token: observer, operation: "wait", arguments: ["timeout": .integer(900)]),
      maximumFrame: host.frameMaximum, deadline: Date().addingTimeInterval(hangGuard))
    let health = try ask(host, "health", token: owner)

    #expect(
      reads.filter { !$0.isSuccess }.isEmpty,
      "every observer read is served, each on a reserve place held for one request only")
    #expect(!attempt.isSuccess, "an observer wait does not park: it is answered with a refusal")
    #expect(health.isSuccess, "the owner still gets in")
  }

  @Test func test_idleConnectionsHoldingEveryOtherPlace_doNotKeepTheOwnerOut() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // The request deadline is long: the idle sockets stay for the whole test.
    let host = try ServiceHost.start(
      storeFolder: folder, requestTimeout: 3600, connectionLimit: 4, ownerReserve: 2,
      requestDeadline: 3600, classificationDeadline: 3600)
    defer { host.stop() }
    let owner = try field("token", of: try ask(host, "owner.credential"))
    // Sockets that never send a request, more than the limit allows.
    let idle = try (0..<6).map { _ in try UnixSocketClient.connect(path: host.socketPath) }
    defer { idle.forEach { $0.close() } }

    let health = try SocketExchange.call(
      socketPath: host.socketPath, request: WireRequest(token: owner, operation: "health"),
      maximumFrame: host.frameMaximum, deadline: Date().addingTimeInterval(hangGuard))

    #expect(health.isSuccess, "the owner's first request is served while a reserve place is free")
  }

  @Test func test_anAgentRequestOnAReserveConnection_isRefusedAtOnce() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(
      storeFolder: folder, requestTimeout: 3600, connectionLimit: 4, ownerReserve: 2,
      requestDeadline: 3600, classificationDeadline: 3600)
    defer { host.stop() }
    let owner = try field("token", of: try ask(host, "owner.credential"))
    let agent = try agent(on: host, owner: owner, name: "a")
    let idle = try (0..<4).map { _ in try UnixSocketClient.connect(path: host.socketPath) }
    defer { idle.forEach { $0.close() } }

    let refused = try SocketExchange.call(
      socketPath: host.socketPath,
      request: WireRequest(
        token: agent.token, operation: "wait", arguments: ["timeout": .integer(1)]),
      maximumFrame: host.frameMaximum, deadline: Date().addingTimeInterval(hangGuard))

    #expect(
      refused.failure?.code == .tooManyConnections,
      "an agent never takes a place kept for the owner")
  }

  @Test func test_theStarterOnAReserveConnection_isRefused() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(
      storeFolder: folder, requestTimeout: 3600, connectionLimit: 4, ownerReserve: 2,
      requestDeadline: 3600, classificationDeadline: 3600)
    defer { host.stop() }
    let owner = try field("token", of: try ask(host, "owner.credential"))
    let starter = try field("token", of: try ask(host, "starter.issue", token: owner))
    let idle = try (0..<4).map { _ in try UnixSocketClient.connect(path: host.socketPath) }
    defer { idle.forEach { $0.close() } }

    let refused = try SocketExchange.call(
      socketPath: host.socketPath,
      request: WireRequest(token: starter, operation: "start.waiting"),
      maximumFrame: host.frameMaximum, deadline: Date().addingTimeInterval(hangGuard))

    #expect(
      refused.failure?.code == .tooManyConnections,
      "a place kept for the owner is not for the program that starts agents")
  }

  @Test func test_aClientThatNeverReadsItsResponse_isCutOffAtTheDeadline() async throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // The setup runs on a host of its own with no short limit: only the client under test meets
    // the deadline.
    let setup = try ServiceHost.start(storeFolder: folder)
    let owner = try field("token", of: try ask(setup, "owner.credential"))
    let sender = try agent(on: setup, owner: owner, name: "sender")
    let reader = try agent(on: setup, owner: owner, name: "reader")
    let body = String(repeating: "b", count: 200_000)
    let sent = try ask(
      setup, "send", token: sender.token,
      [
        "to": .array([.string(reader.id)]), "subject": .string("big"), "body": .string(body),
      ])
    let messageID = try field("id", of: sent)
    setup.stop()
    // The per-read timeout never ends, so only a deadline over the whole write can cut the client.
    let host = try ServiceHost.start(
      storeFolder: folder, requestTimeout: 3600, requestDeadline: 5)
    defer { host.stop() }

    let client = try UnixSocketClient.connect(path: host.socketPath)
    defer { client.close() }
    let request = WireRequest(
      token: reader.token, operation: "read", arguments: ["id": .string(messageID)])
    try FrameCodec(maximumSize: host.frameMaximum).writeFrame(
      try WireCoding.encode(request), to: client)
    let isCut = await offPool { host.waitForClosedConnections(1, upTo: hangGuard) }
    try #require(isCut, "the service cut the client that never reads")

    let received = await offPool {
      var total = 0
      while true {
        let chunk = (try? client.read(upTo: 65536)) ?? Data()
        if chunk.isEmpty { break }
        total += chunk.count
      }
      return total
    }

    #expect(
      received < 100_000,
      "the service stopped writing at the deadline; the client got \(received) bytes of 200000+")
  }
}
