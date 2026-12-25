import CommunicationLineService
import CommunicationLineWire
import Foundation
import Testing

/// Deadlines that pass when the test says so, so that no result depends on how long a step took.
private final class ManualDeadlines: DeadlineScheduling, @unchecked Sendable {
  private let lock = NSLock()
  private var actions: [@Sendable () -> Void] = []
  private var total = 0
  /// Signalled once for every deadline the service sets.
  let set = DispatchSemaphore(value: 0)

  /// How many deadlines the service has set so far.
  var count: Int { lock.withLock { total } }

  func schedule(after delay: TimeInterval, _ action: @escaping @Sendable () -> Void) {
    lock.withLock {
      actions.append(action)
      total += 1
    }
    set.signal()
  }

  func stop() { lock.withLock { actions.removeAll() } }

  /// Every deadline set so far passes now.
  func pass() {
    let due = lock.withLock {
      let due = actions
      actions.removeAll()
      return due
    }
    for action in due { action() }
  }
}

private final class Answer: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Result<WireResponse, any Error>?
  let arrived = DispatchSemaphore(value: 0)

  var value: Result<WireResponse, any Error>? { lock.withLock { stored } }

  func deliver(_ result: Result<WireResponse, any Error>) {
    lock.withLock { stored = result }
    arrived.signal()
  }
}

@Suite(.timeLimit(.minutes(10))) struct RequestDeadlineTests {
  private func start(_ deadlines: ManualDeadlines) throws -> (ServiceHost, URL) {
    let folder = URL(
      fileURLWithPath: "/tmp/cld-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    let host = try ServiceHost.start(
      storeFolder: folder, requestTimeout: 3600, makeDeadlines: { deadlines })
    return (host, folder)
  }

  private func call(
    _ host: ServiceHost, _ operation: String, token: String? = nil,
    _ arguments: [String: WireValue] = [:]
  ) throws -> WireResponse {
    try SocketExchange.call(
      socketPath: host.socketPath,
      request: WireRequest(token: token, operation: operation, arguments: arguments),
      maximumFrame: host.frameMaximum, deadline: Date().addingTimeInterval(hangGuard))
  }

  private func field(_ name: String, of response: WireResponse) throws -> String {
    guard case .object(let fields)? = response.result, case .string(let value)? = fields[name]
    else { throw POSIXError(.EIO) }
    return value
  }

  @Test func test_aRequestThatHasArrived_isAnswered_evenWhenTheDeadlinePassesBeforeItsAnswer()
    async throws
  {
    let deadlines = ManualDeadlines()
    let (host, folder) = try start(deadlines)
    defer {
      host.stop()
      try? FileManager.default.removeItem(at: folder)
    }
    let owner = try field("token", of: try call(host, "owner.credential"))
    func agent(_ name: String) throws -> (id: String, token: String) {
      let id = try field(
        "id",
        of: try call(
          host, "principal.create", token: owner,
          ["family": .string("A"), "role": .string("agent"), "name": .string(name)]))
      let issued = try call(host, "credential.issue", token: owner, ["principal": .string(id)])
      return (id, try field("token", of: issued))
    }
    let alice = try agent("alice")
    let bob = try agent("bob")
    let answer = Answer()
    Thread.detachNewThread {
      answer.deliver(
        Result {
          try call(host, "wait", token: alice.token, ["timeout": .integer(900)])
        })
    }
    try #require(await offPool { host.waitForParkedWaits(1, upTo: hangGuard) }, "the wait parked")

    deadlines.pass()
    let sent = try call(
      host, "send", token: bob.token,
      ["to": .array([.string(alice.id)]), "subject": .string("s"), "body": .string("b")])

    #expect(sent.isSuccess, "a letter that ends the wait")
    try #require(await signalled(answer.arrived), "the wait ended")
    let response = try #require(answer.value).get()
    #expect(response.isSuccess, "the deadline covers the sending of a request, not its answer")
  }

  @Test func test_aClientThatIsStillSending_isCutAtTheDeadline_setWhenItConnected() async throws {
    let deadlines = ManualDeadlines()
    let (host, folder) = try start(deadlines)
    defer {
      host.stop()
      try? FileManager.default.removeItem(at: folder)
    }
    let stream = try UnixSocketClient.connect(
      path: host.socketPath, deadline: Date().addingTimeInterval(hangGuard))
    defer { stream.close() }
    // Half of a frame of one mebibyte: far more than a socket holds, so when the write returns
    // the service has been reading the request for a while.
    try await offPool {
      try stream.write(Data([0, 0x10, 0, 0]))
      try stream.write(Data(repeating: 0x20, count: 512 * 1024))
    }
    try #require(await signalled(deadlines.set), "a deadline is set for the connection")
    #expect(deadlines.count == 1, "and no byte that arrives renews it")

    deadlines.pass()
    // The service closes its side; what the client sees is the end of the stream or a reset.
    var closed = false
    do {
      closed = try await offPool { try stream.read(upTo: 1).isEmpty }
    } catch let error as UnixSocketError {
      closed = error != .system(operation: "read", code: ETIMEDOUT)
    }

    #expect(closed, "the service closed the connection that never finished its request")
  }
}
