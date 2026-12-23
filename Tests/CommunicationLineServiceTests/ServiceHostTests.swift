import CommunicationLineService
import CommunicationLineWire
import Darwin
import Foundation
import Testing

private struct FixedPeerReader: PeerCredentialReader {
  let userID: UInt32

  func effectiveUserID(ofSocket descriptor: Int32) throws -> UInt32 { userID }
}

private func shortFolder() -> URL {
  URL(fileURLWithPath: "/tmp/cl-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
}

private func mode(of path: String) throws -> Int {
  var info = stat()
  guard lstat(path, &info) == 0 else { throw POSIXError(.ENOENT) }
  return Int(info.st_mode & 0o7777)
}

/// Leaves a socket file behind with nobody listening, like a service that was killed.
private func leaveStaleSocket(at path: String) throws {
  let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  withUnsafeMutableBytes(of: &address.sun_path) { buffer in
    for (index, byte) in path.utf8.enumerated() { buffer[index] = byte }
  }
  let bound = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
  close(descriptor)
  guard bound == 0 else { throw POSIXError(.EADDRINUSE) }
}

@Suite(.timeLimit(.minutes(10))) struct ServiceHostTests {
  private func ask(_ host: ServiceHost, _ request: WireRequest) throws -> WireResponse {
    try SocketExchange.call(
      socketPath: host.socketPath, request: request, maximumFrame: host.frameMaximum)
  }

  @Test func test_start_createsAPrivateFolderAndAPrivateSocket() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let host = try ServiceHost.start(storeFolder: folder)
    defer { host.stop() }

    #expect(try mode(of: folder.path) == 0o700, "the store folder is private to the owner")
    #expect(try mode(of: host.socketPath) == 0o600, "the socket file is private to the owner")
    #expect(
      host.socketPath.hasPrefix(folder.path + "/"), "the socket lives inside the store folder")
  }

  @Test func test_aRequestOverTheSocket_isAnsweredByTheDispatcher() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(storeFolder: folder)
    defer { host.stop() }

    let bootstrap = try ask(host, WireRequest(token: nil, operation: "owner.credential"))
    #expect(bootstrap.isSuccess, "the owner credential is issued over the socket")
    let bad = try ask(host, WireRequest(token: nil, operation: "no.such.op"))
    #expect(bad.failure?.code == .badRequest, "a failure comes back as a typed failure")
  }

  @Test func test_aSecondInstanceOnTheSameStore_isRefused() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = try ServiceHost.start(storeFolder: folder)

    #expect(throws: ServiceHostError.alreadyRunning) {
      _ = try ServiceHost.start(storeFolder: folder)
    }
    #expect(
      try ask(first, WireRequest(token: nil, operation: "no.such.op")).failure?.code == .badRequest,
      "the first instance is not disturbed")

    first.stop()
    let again = try ServiceHost.start(storeFolder: folder)
    again.stop()
  }

  @Test func test_aStaleSocketOfADeadInstance_isReplaced() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let stalePath = folder.appendingPathComponent(ServiceHost.socketName).path
    try leaveStaleSocket(at: stalePath)

    let host = try ServiceHost.start(storeFolder: folder)
    defer { host.stop() }

    let response = try ask(host, WireRequest(token: nil, operation: "no.such.op"))
    #expect(response.failure?.code == .badRequest, "the new instance serves on the old path")
  }

  @Test func test_aSocketOfAnotherUser_isNotReplaced() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = try ServiceHost.start(storeFolder: folder)
    let path = first.socketPath
    first.stop()
    try leaveStaleSocket(at: path)
    let someoneElse = UInt32(geteuid()) + 1

    #expect(
      throws: ServiceHostError.unexpectedFileAtSocketPath(path),
      "a socket the service's user does not own is left alone"
    ) {
      _ = try ServiceHost.start(storeFolder: folder, userID: someoneElse)
    }
    #expect(FileManager.default.fileExists(atPath: path), "the foreign socket file is still there")
  }

  @Test func test_aPeerWithAnotherUserID_isNotServed() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(
      storeFolder: folder, peerReader: FixedPeerReader(userID: geteuid() &+ 1))
    defer { host.stop() }

    #expect(throws: (any Error).self, "the connection is closed without an answer") {
      _ = try ask(host, WireRequest(token: nil, operation: "owner.credential"))
    }
    let ownFolder = shortFolder()
    defer { try? FileManager.default.removeItem(at: ownFolder) }
    let owner = try ServiceHost.start(
      storeFolder: ownFolder, peerReader: FixedPeerReader(userID: geteuid()))
    defer { owner.stop() }
    #expect(
      try ask(owner, WireRequest(token: nil, operation: "no.such.op")).failure?.code == .badRequest,
      "a peer with the service's own user ID is served")
  }

  @Test func test_oneRequestPerConnection_thenTheConnectionIsClosed() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(storeFolder: folder)
    defer { host.stop() }
    let stream = try UnixSocketClient.connect(path: host.socketPath)
    let codec = FrameCodec(maximumSize: host.frameMaximum)
    let request = try WireCoding.encode(WireRequest(token: nil, operation: "no.such.op"))

    try codec.writeFrame(request, to: stream)
    _ = try codec.readFrame(from: stream)

    #expect(try codec.readFrame(from: stream) == nil, "the service closes after its answer")
  }

  @Test func test_anOversizedFrame_isAnsweredWithATypedFailure() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(storeFolder: folder)
    defer { host.stop() }
    let stream = try UnixSocketClient.connect(path: host.socketPath)

    try stream.write(Data([0x7F, 0xFF, 0xFF, 0xFF]))
    let answer = try FrameCodec(maximumSize: host.frameMaximum).readFrame(from: stream)

    let response = try WireCoding.decodeResponse(try #require(answer))
    #expect(response.failure?.code == .frameTooLarge, "the oversized frame is refused by name")
  }

  @Test func test_aFrameThatIsNotARequest_isABadRequest() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(storeFolder: folder)
    defer { host.stop() }
    let stream = try UnixSocketClient.connect(path: host.socketPath)
    let codec = FrameCodec(maximumSize: host.frameMaximum)

    try codec.writeFrame(Data("not json".utf8), to: stream)
    let answer = try codec.readFrame(from: stream)

    let response = try WireCoding.decodeResponse(try #require(answer))
    #expect(response.failure?.code == .badRequest, "garbage is a bad request")
  }

  @Test func test_aClientThatSendsNothing_isDroppedAfterTheRequestTimeout() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // Only the request timeout can close the connection: the request deadline is far off.
    let host = try ServiceHost.start(
      storeFolder: folder, requestTimeout: 0.5, requestDeadline: 3600)
    defer { host.stop() }
    let stream = try UnixSocketClient.connect(
      path: host.socketPath, deadline: Date().addingTimeInterval(hangGuard))

    let answer = try FrameCodec(maximumSize: host.frameMaximum).readFrame(from: stream)

    #expect(answer == nil, "the service closed the silent connection")
  }

  @Test func test_stop_removesTheSocketAndEndsAParkedWait() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(storeFolder: folder)
    let owner = try ask(host, WireRequest(token: nil, operation: "owner.credential"))
    let ownerToken = try #require(
      { () -> String? in
        guard case .object(let fields)? = owner.result, case .string(let token)? = fields["token"]
        else { return nil }
        return token
      }())
    let path = host.socketPath

    host.stop()

    #expect(!FileManager.default.fileExists(atPath: path), "the socket file is removed")
    #expect(throws: (any Error).self, "nobody answers any more") {
      _ = try SocketExchange.call(
        socketPath: path, request: WireRequest(token: ownerToken, operation: "rule.list"),
        maximumFrame: 4096)
    }
  }

  @Test func test_stop_closesTheDatabaseAndFoldsItsLog() throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(storeFolder: folder)
    _ = try ask(host, WireRequest(token: nil, operation: "owner.credential"))
    let log = folder.appendingPathComponent(ServiceRuntime.databaseName + "-wal").path
    let before = (try? FileManager.default.attributesOfItem(atPath: log)[.size] as? Int) ?? 0
    #expect(before > 0, "the running service has records in its write-ahead log")

    host.stop()

    let after = (try? FileManager.default.attributesOfItem(atPath: log)[.size] as? Int) ?? 0
    #expect(after == 0, "stopping closes the database, which empties the log")
  }

  @Test func test_waitUntilStopped_returnsOnlyAfterTheStopHasFinished() async throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(storeFolder: folder)
    let log = folder.appendingPathComponent(ServiceRuntime.databaseName + "-wal").path
    _ = try ask(host, WireRequest(token: nil, operation: "owner.credential"))
    Thread.detachNewThread {
      Thread.sleep(forTimeInterval: 0.2)
      host.stop()
    }

    await offPool { host.waitUntilStopped() }

    let size = (try? FileManager.default.attributesOfItem(atPath: log)[.size] as? Int) ?? 0
    #expect(size == 0, "the database is already closed when the wait returns")
    #expect(throws: Never.self, "the instance lock is already released when the wait returns") {
      try ServiceHost.start(storeFolder: folder).stop()
    }
  }

  @Test func test_stop_answersAParkedWaitInsteadOfDroppingIt() async throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(storeFolder: folder)
    let owner = try tokenOf(try ask(host, WireRequest(token: nil, operation: "owner.credential")))
    let created = try ask(
      host,
      WireRequest(
        token: owner, operation: "principal.create",
        arguments: ["family": .string("f"), "role": .string("agent"), "name": .string("a")]))
    guard case .object(let fields)? = created.result, case .string(let id)? = fields["id"] else {
      Issue.record("principal.create gave no id")
      return
    }
    let agent = try tokenOf(
      try ask(
        host,
        WireRequest(
          token: owner, operation: "credential.issue", arguments: ["principal": .string(id)])
      ))
    let outcome = Box<Result<WireResponse, any Error>?>(nil)
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      outcome.value = Result {
        try SocketExchange.call(
          socketPath: host.socketPath,
          request: WireRequest(
            token: agent, operation: "wait", arguments: ["timeout": .integer(900)]),
          maximumFrame: host.frameMaximum)
      }
      done.signal()
    }
    #expect(await host.waitUntilParked(count: 1), "the wait has parked")

    host.stop()

    #expect(
      await offPool { done.wait(timeout: .now() + hangGuard) == .success },
      "the parked client got an answer")
    #expect(
      (try? outcome.value?.get())?.isSuccess == true,
      "the parked client was answered, not cut off")
  }

  private func tokenOf(_ response: WireResponse) throws -> String {
    guard case .object(let fields)? = response.result, case .string(let token)? = fields["token"]
    else { throw POSIXError(.EINVAL) }
    return token
  }
}

private final class Box<Value>: @unchecked Sendable {
  var value: Value
  init(_ value: Value) { self.value = value }
}

@Suite(.timeLimit(.minutes(10))) struct ScheduledCleanupTests {
  private func ask(
    _ host: ServiceHost, _ operation: String, token: String? = nil,
    _ arguments: [String: WireValue] = [:]
  ) throws -> WireResponse {
    try SocketExchange.call(
      socketPath: host.socketPath,
      request: WireRequest(token: token, operation: operation, arguments: arguments),
      maximumFrame: host.frameMaximum)
  }

  private func token(_ response: WireResponse) throws -> String {
    guard case .object(let fields)? = response.result, case .string(let value)? = fields["token"]
    else { throw POSIXError(.EIO) }
    return value
  }

  private func id(_ response: WireResponse) throws -> String {
    guard case .object(let fields)? = response.result, case .string(let value)? = fields["id"]
    else { throw POSIXError(.EIO) }
    return value
  }

  /// Reads the store from outside until `table` has `expected` rows. A scheduled cleanup gives no
  /// notification, so the rows are looked at again until they are there.
  private func waitForCount(_ table: String, _ expected: Int, in folder: URL) async throws {
    let raw = try RawFile(folder: folder)
    while try raw.count(table) != expected {
      try await Task.sleep(for: .seconds(0.05))
    }
  }

  /// Sends one message from alice to bob and has bob acknowledge it, over the socket.
  private func acknowledgedMail(_ host: ServiceHost) throws {
    let owner = try token(try ask(host, "owner.credential"))
    let alice = try ask(
      host, "principal.create", token: owner,
      ["family": .string("A"), "role": .string("agent"), "name": .string("alice")])
    let bob = try ask(
      host, "principal.create", token: owner,
      ["family": .string("A"), "role": .string("agent"), "name": .string("bob")])
    let aliceToken = try token(
      try ask(host, "credential.issue", token: owner, ["principal": .string(try id(alice))]))
    let bobToken = try token(
      try ask(host, "credential.issue", token: owner, ["principal": .string(try id(bob))]))
    let sent = try ask(
      host, "send", token: aliceToken,
      ["to": .array([.string(try id(bob))]), "subject": .string("s"), "body": .string("b")])
    _ = try ask(host, "acknowledge", token: bobToken, ["id": .string(try id(sent))])
  }

  @Test func test_theService_runsCleanupOnItsOwnInterval() async throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let clock = TestClock()
    let host = try ServiceHost.start(storeFolder: folder, clock: clock, cleanupInterval: 0.05)
    defer { host.stop() }
    try acknowledgedMail(host)
    // Several cleanup intervals: nothing may happen while the mail is inside its retention.
    try await Task.sleep(for: .seconds(3))
    #expect(
      try RawFile(folder: folder).count("messages") == 1, "inside the window nothing is deleted")

    clock.advance(days: 91)

    // Returns once the service has deleted the mail by itself, past its retention.
    try await waitForCount("messages", 0, in: folder)
  }

  @Test func test_cleanup_doesNotRunBecauseAConnectionCameAndWent() async throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let clock = TestClock()
    let host = try ServiceHost.start(storeFolder: folder, clock: clock, cleanupInterval: 3600)
    defer { host.stop() }
    try acknowledgedMail(host)
    clock.advance(days: 91)

    for _ in 0..<5 { _ = try ask(host, "no.such.op") }
    try await Task.sleep(for: .seconds(0.5))

    #expect(
      try RawFile(folder: folder).count("messages") == 1,
      "cleanup waits for its interval, whatever else the service is doing")
  }
}

/// Sends one byte every few milliseconds on a stream until stopped: every single read of the
/// service stays inside its per-read timeout.
private final class Trickle: @unchecked Sendable {
  private let lock = NSLock()
  private var stopped = false
  private var written = 0
  private let finished = DispatchSemaphore(value: 0)

  var bytesWritten: Int { lock.withLock { written } }

  init(_ stream: FileDescriptorStream) {
    Thread.detachNewThread { [self] in
      while !lock.withLock({ stopped }) {
        do { try stream.write(Data([0x20])) } catch { break }
        lock.withLock { written += 1 }
        Thread.sleep(forTimeInterval: 0.02)
      }
      finished.signal()
    }
  }

  func stop() {
    lock.withLock { stopped = true }
    finished.wait()
  }
}

@Suite(.timeLimit(.minutes(10))) struct ConnectionLimitTests {
  private func ownerCredentialSucceeds(_ host: ServiceHost) -> Bool {
    (try? SocketExchange.call(
      socketPath: host.socketPath, request: WireRequest(token: nil, operation: "owner.credential"),
      maximumFrame: host.frameMaximum))?.isSuccess == true
  }

  @Test func test_aConnectionPastTheLimit_isAnsweredAtOnce_andAFreedPlaceIsUsable() async throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(
      storeFolder: folder, requestTimeout: 3600, connectionLimit: 2, ownerReserve: 0,
      requestDeadline: 3600, classificationDeadline: 3600)
    defer { host.stop() }
    let first = try UnixSocketClient.connect(path: host.socketPath)
    let second = try UnixSocketClient.connect(path: host.socketPath)

    let answer = try SocketExchange.call(
      socketPath: host.socketPath, request: WireRequest(token: nil, operation: "owner.credential"),
      maximumFrame: host.frameMaximum)

    #expect(
      answer.failure?.code == .tooManyConnections, "the service said why it would not take it")
    first.close()
    // The refused connection and the one just closed: then the service has a place again.
    let freed = await offPool { host.waitForClosedConnections(2, upTo: hangGuard) }
    #expect(freed, "both connections ended")
    #expect(ownerCredentialSucceeds(host), "a place that was freed serves the next request")
    second.close()
  }

  @Test func test_aTricklingClient_isClosedAtTheRequestDeadline() async throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // The per-read timeout is far longer than anything this test waits for, so only the request
    // deadline can close the connection. The test waits for the close itself, not for a moment on
    // the clock; the client's own deadline only keeps a broken service from hanging the test.
    let host = try ServiceHost.start(
      storeFolder: folder, requestTimeout: 3600, requestDeadline: 0.4)
    defer { host.stop() }
    let stream = try UnixSocketClient.connect(
      path: host.socketPath, deadline: Date().addingTimeInterval(hangGuard))
    try stream.write(Data([0, 0, 3, 0xE8]))
    let trickling = Trickle(stream)
    defer { trickling.stop() }

    // The service closes its side; what the client sees is the end of the stream or a reset.
    var closed = false
    do {
      closed = try await offPool { try stream.read(upTo: 1).isEmpty }
    } catch let error as UnixSocketError {
      closed = error != .system(operation: "read", code: ETIMEDOUT)
    }

    #expect(closed, "the service closed the connection that never finished its request")
    #expect(trickling.bytesWritten > 0, "the client was still sending when it was cut off")
  }

  @Test func test_aRequestThatArrivesInTime_isAnswered_evenWhenItsAnswerComesAfterTheDeadline()
    async throws
  {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // The setup runs on a host of its own with no short limit: only the wait meets the deadline.
    let setup = try ServiceHost.start(storeFolder: folder)
    func call(_ operation: String, token: String? = nil, _ arguments: [String: WireValue] = [:])
      throws -> WireResponse
    {
      try SocketExchange.call(
        socketPath: setup.socketPath,
        request: WireRequest(token: token, operation: operation, arguments: arguments),
        maximumFrame: setup.frameMaximum)
    }
    func field(_ response: WireResponse, _ key: String) throws -> String {
      guard case .object(let fields)? = response.result, case .string(let value)? = fields[key]
      else { throw POSIXError(.EIO) }
      return value
    }
    let owner = try field(try call("owner.credential"), "token")
    let agent = try field(
      try call(
        "principal.create", token: owner,
        ["family": .string("A"), "role": .string("agent"), "name": .string("alice")]), "id")
    let token = try field(
      try call("credential.issue", token: owner, ["principal": .string(agent)]), "token")

    setup.stop()
    let host = try ServiceHost.start(storeFolder: folder, requestDeadline: 3)
    defer { host.stop() }

    // The wait is sent in one piece right after the connection and answers after the deadline.
    let answer = try await offPool {
      try SocketExchange.call(
        socketPath: host.socketPath,
        request: WireRequest(token: token, operation: "wait", arguments: ["timeout": .integer(4)]),
        maximumFrame: host.frameMaximum)
    }

    #expect(answer.isSuccess, "the deadline covers the sending of a request, not its answer")
  }
}

@Suite(.timeLimit(.minutes(10))) struct ParkedWaitDisconnectTests {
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

  private func agent(on host: ServiceHost, owner: String, name: String) throws -> String {
    let created = try ask(
      host, "principal.create", token: owner,
      ["family": .string("f"), "role": .string("agent"), "name": .string(name)])
    return try field(
      "token",
      of: try ask(
        host, "credential.issue", token: owner,
        ["principal": .string(try field("id", of: created))]))
  }

  /// Sends a wait over a raw connection and returns the connection, without reading the answer.
  /// The wait asks for far longer than any bound of these tests, so that only the disconnect can
  /// end it in time.
  private func park(_ host: ServiceHost, token: String) throws -> FileDescriptorStream {
    let client = try UnixSocketClient.connect(path: host.socketPath)
    let request = WireRequest(
      token: token, operation: "wait", arguments: ["timeout": .integer(600)])
    try FrameCodec(maximumSize: host.frameMaximum).writeFrame(
      try WireCoding.encode(request), to: client)
    return client
  }

  @Test func test_aParkedWait_endsWhenItsClientDisconnects_andFreesItsConnectionPlace()
    async throws
  {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // Neither the silent connection below nor the wait may end by itself within this test.
    let host = try ServiceHost.start(
      storeFolder: folder, requestTimeout: 3600, connectionLimit: 2, ownerReserve: 0,
      requestDeadline: 3600, classificationDeadline: 3600)
    defer { host.stop() }
    let owner = try field("token", of: try ask(host, "owner.credential"))
    let waiter = try agent(on: host, owner: owner, name: "a")
    let parked = try park(host, token: waiter)
    #expect(await host.waitUntilParked(count: 1), "the wait has parked")
    // The second place is taken by a connection that stays silent, so the next request can only
    // be served once the parked wait has let go of its place.
    let filler = try UnixSocketClient.connect(path: host.socketPath)
    defer { filler.close() }
    parked.close()

    // Several connections come and go before this one, so there is no count to wait for.
    var listed: WireResponse?
    while listed?.isSuccess != true {
      listed = try? ask(host, "activity.list", token: owner)
      if listed?.isSuccess != true { try await Task.sleep(for: .seconds(0.05)) }
    }

    #expect(listed?.isSuccess == true, "the wait ended and gave its connection place back")
    let listing = String(describing: listed?.result)
    #expect(listing.contains("wait"), "the wait was recorded")
  }

  @Test func test_aParkedWait_whoseClientDisconnected_freesItsWaiterSlot() async throws {
    let folder = shortFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try ServiceHost.start(storeFolder: folder, requestTimeout: 3600)
    defer { host.stop() }
    let owner = try field("token", of: try ask(host, "owner.credential"))
    for key in ["limits.waits.principal", "limits.waits.global"] {
      _ = try ask(
        host, "setting.set", token: owner, ["key": .string(key), "value": .integer(1)])
    }
    let waiter = try agent(on: host, owner: owner, name: "a")
    let parked = try park(host, token: waiter)
    #expect(await host.waitUntilParked(count: 1), "the wait has parked")
    parked.close()

    var outcome = "refused"
    while outcome != "timeout" {
      let answer = try await offPool {
        try ask(host, "wait", token: waiter, ["timeout": .integer(1)])
      }
      outcome = (try? field("outcome", of: answer)) ?? "refused"
      if outcome != "timeout" { try await Task.sleep(for: .seconds(0.05)) }
    }

    #expect(outcome == "timeout", "the same agent can wait again: the dead wait gave up its slot")
  }
}
