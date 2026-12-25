import CommunicationLineWire
import Darwin
import Foundation
import Testing

/// Two processes that ask to start at the same moment, against one real service.
@Suite(.timeLimit(.minutes(10))) struct StartRaceEndToEndTests {
  /// A client process that holds a connection to the service and sends its one request when told.
  private final class Client {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let frame: Data

    init(_ world: EndToEndWorld, _ request: WireRequest) throws {
      let sink = Sink()
      try FrameCodec(maximumSize: 1 << 20).writeFrame(WireCoding.encode(request), to: sink)
      frame = sink.data
      process.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
      process.arguments = ["-U", world.socketPath]
      process.standardInput = input
      process.standardOutput = output
      try process.run()
    }

    func send() throws {
      try input.fileHandleForWriting.write(contentsOf: frame)
      try input.fileHandleForWriting.close()
    }

    /// The result of the answer. Blocks: call it off the pool.
    func result() throws -> [String: WireValue] {
      let answer = output.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      let response = try WireCoding.decodeResponse(answer.dropFirst(FrameCodec.headerSize))
      guard case .object(let fields)? = response.result else {
        throw ProcessError.didNotStart("refused: \(String(decoding: answer, as: UTF8.self))")
      }
      return fields
    }
  }

  private final class Sink: ByteSink {
    private(set) var data = Data()
    func write(_ bytes: Data) throws { data.append(bytes) }
  }

  private func ask(
    _ world: EndToEndWorld, _ operation: String, _ token: String,
    _ arguments: [String: WireValue]
  ) async throws -> [String: WireValue] {
    try await offPool {
      let client = try Client(
        world, WireRequest(token: token, operation: operation, arguments: arguments))
      try client.send()
      return try client.result()
    }
  }

  /// An agent in an idle session, waiting with one letter that may start it.
  private func waitingAgent(
    _ world: EndToEndWorld, _ name: String, from sender: Principal
  ) async throws -> Principal {
    let agent = try await world.enrol(family: "A", name: name)
    _ = try await ask(
      world, "start_rule.add", world.ownerTokenValue,
      ["agent": .string(agent.id), "source_family": .string("A"), "kind": .string("wake")])
    _ = try await ask(
      world, "presence.report", agent.token,
      [
        "client": .string("c"), "coverage": .string("turn_end"), "session_id": .string("s"),
        "state": .string("open"), "turn": .string("idle"),
        "client_pid": .integer(Int64(getpid())),
      ])
    _ = try await world.send(from: sender, to: agent, subject: "work")
    return agent
  }

  private func starter(_ world: EndToEndWorld) async throws -> String {
    try await ask(world, "starter.issue", world.ownerTokenValue, [:])["token"].flatMap {
      if case .string(let token) = $0 { return token }
      return nil
    } ?? ""
  }

  /// Both processes are connected before either sends.
  private func race(_ world: EndToEndWorld, _ starter: String, _ agents: [Principal]) async throws
    -> [String]
  {
    try await offPool {
      let clients = try agents.map { agent in
        try Client(
          world,
          WireRequest(
            token: starter, operation: "start.reserve",
            arguments: [
              "agent": .string(agent.id), "kind": .string("wake"), "session_id": .string("s"),
            ]))
      }
      for client in clients { try client.send() }
      return try clients.map { client in
        let result = try client.result()
        if case .string(let reason)? = result["reason"] { return reason }
        return "admitted"
      }.sorted()
    }
  }

  @Test func test_twoProcessesForOneAgent_oneStarts() async throws {
    let world = try await EndToEndWorld.make()
    let sender = try await world.enrol(family: "A", name: "sender")
    let agent = try await waitingAgent(world, "agent", from: sender)
    let token = try await starter(world)

    let answers = try await race(world, token, [agent, agent])

    #expect(
      answers == ["admitted", "nothing_waits"], "one start: the second finds the letter used")
  }

  @Test func test_twoProcessesForTheLastPlaceOfAll_oneStarts() async throws {
    let world = try await EndToEndWorld.make()
    try world.require(
      await world.asOwner(["setting", "set", "limits.starts.cold.global", "1"]), "setting set")
    let sender = try await world.enrol(family: "A", name: "sender")
    let first = try await waitingAgent(world, "first", from: sender)
    let second = try await waitingAgent(world, "second", from: sender)
    let token = try await starter(world)

    let answers = try await race(world, token, [first, second])

    #expect(answers == ["admitted", "global_limit"], "the limit is not passed")
  }
}
