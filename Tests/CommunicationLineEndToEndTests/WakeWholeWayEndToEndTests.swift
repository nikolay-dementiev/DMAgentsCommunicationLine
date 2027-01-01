import CommunicationLineDomain
import CommunicationLineStart
import CommunicationLineSystem
import Darwin
import Foundation
import Testing

/// The socket of a client session that this test plays: the test process is the session.
private final class FakeInbox: @unchecked Sendable {
  let folder = ShortFolder()
  var path: String { folder.path + "/inbox" }
  private var listener: Int32 = -1

  init() throws {
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    listener = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let name = Array(path.utf8)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name) }
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    try #require(bound == 0 && listen(listener, 4) == 0, "listening")
    chmod(path, 0o600)
    _ = fcntl(listener, F_SETFL, O_NONBLOCK)
  }

  deinit { close(listener) }

  /// Every line that arrived since the last call.
  func lines() -> [String] {
    var lines: [String] = []
    while true {
      let connection = accept(listener, nil, nil)
      guard connection >= 0 else { return lines }
      _ = fcntl(connection, F_SETFL, O_NONBLOCK)
      var buffer = [UInt8](repeating: 0, count: 4096)
      let count = read(connection, &buffer, buffer.count)
      close(connection)
      lines.append(String(decoding: buffer.prefix(max(count, 0)), as: UTF8.self))
    }
  }
}

/// From the report of a hook to the line in the session, and back.
struct WakeWholeWayEndToEndTests {
  private struct Scene {
    let world: EndToEndWorld
    let reader: Principal
    let starterToken: String
    let inbox: FakeInbox

    var store: URL { URL(fileURLWithPath: world.store.path, isDirectory: true) }

    /// `presence report` as the hook runs it: the address is in its environment.
    func report(_ turn: String, _ facts: [String]) async throws {
      let token = world.tokenFile(holding: reader.token)
      let arguments =
        [
          "--store", world.store.path, "--token-file", token, "presence", "report", "--client",
          "claude-code", "--coverage", "wakes", "--session-id", "s1", "--state", "open", "--turn",
          turn, "--client-pid", "\(getpid())",
        ] + facts
      let address = inbox.path
      let (status, said): (Int32?, String) = try await offPool {
        let child = try Child(
          try builtExecutable("commline"), arguments,
          environment: ["CLAUDE_CODE_MESSAGING_SOCKET": address])
        return (child.waitForExit(), child.standardError)
      }
      #expect(status == 0 && said.isEmpty, "reported: \(said)")
    }

    func idle() async throws {
      try await report(
        "idle", ["--end", "finished", "--background", "none", "--permissions", "asked"])
    }

    func busy() async throws {
      try await report("busy", ["--background", "unknown", "--permissions", "asked"])
    }

    /// One look of a new runner whose clock is ahead, so that the session has been quiet.
    func look() async throws -> AgentStatus? {
      let store = self.store
      let token = starterToken
      let agent = PrincipalID(reader.id)
      return try await offPool {
        let processes = SystemProcessInspector()
        let opened = try StartRunner.open(
          storeFolder: store, token: token, now: { Date() + 600 }, complain: { _ in }
        ) { log in
          WakeStarter(
            consents: ConsentStore(storeFolder: store),
            sessions: SessionFiles(storeFolder: store), processes: processes,
            poster: SocketInboxPoster(processes: processes), log: log)
        }
        let runner = try #require(opened, "the only runner")
        _ = runner.look()
        let snapshot = try StartStateReading.read(storeFolder: store, now: Date() + 600)
        // Without this a look that failed would read like an agent nothing is said about.
        let agents = try #require(snapshot?.agents, "the look reached the service")
        return agents[agent]
      }
    }
  }

  private func scene() async throws -> Scene {
    let world = try await EndToEndWorld.make()
    let writer = try await world.enrol(family: "A", name: "writer")
    let reader = try await world.enrol(family: "A", name: "reader")
    let rule = try await world.asOwner(
      ["autostart", "allow", "--agent", reader.id, "--from-principal", writer.id])
    try #require(rule.status == 0, "\(rule.err)")
    let token = try await world.issuedAsOwner(["starter", "issue"])
    try ConsentStore(storeFolder: URL(fileURLWithPath: world.store.path, isDirectory: true))
      .add(PrincipalID(reader.id), madeRules: [])
    _ = try await world.send(from: writer, to: reader, subject: "one letter")
    return Scene(world: world, reader: reader, starterToken: token, inbox: try FakeInbox())
  }

  @Test func test_aQuietSession_getsOneLine_andNothingMoreOnceItsMailIsTaken() async throws {
    let scene = try await scene()
    try await scene.idle()

    _ = try await scene.look()
    let lines = scene.inbox.lines()
    try await scene.busy()
    for letter in try await scene.world.inboxIDs(of: scene.reader) {
      let taken = try await scene.world.run(["acknowledge", letter], token: scene.reader.token)
      #expect(taken.status == 0, "\(taken.err)")
    }
    try await scene.idle()
    let after = try await scene.look()
    let line =
      #"{"type":"user","message":{"role":"user","content":"Mail is waiting. Run your mail command."}}"#

    #expect(lines == [line + "\n"], "one fixed line")
    #expect(after == nil, "nothing waits, nothing is said about the agent")
    #expect(scene.inbox.lines().isEmpty, "and nothing more is posted")
  }

  @Test func test_aSessionThatIgnoresTheLine_isSaidSoAndGetsNoSecondLine() async throws {
    let scene = try await scene()
    try await scene.idle()

    _ = try await scene.look()
    let first = scene.inbox.lines()
    let shown = try await scene.look()

    #expect(first.count == 1, "posted")
    #expect(shown?.state == .held && shown?.reason == "no_activity", "\(String(describing: shown))")
    #expect(scene.inbox.lines().isEmpty, "no second line")
  }

  @Test func test_aSessionInItsTurn_getsNoLine() async throws {
    let scene = try await scene()
    try await scene.busy()

    let shown = try await scene.look()

    #expect(shown?.reason == "turn_open", "\(String(describing: shown))")
    #expect(scene.inbox.lines().isEmpty, "nothing posted")
  }
}
