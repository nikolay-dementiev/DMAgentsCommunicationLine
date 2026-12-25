import AgentMailShared
import AgentMailApplication
import AgentMailHook
import AgentMailTestSupport
import Foundation
import Testing

private struct Tree: ProcessAncestry {
  let hook: Int32
  let client: Int32
  func parent(of pid: Int32) -> Int32? { pid == hook ? client : (pid == client ? 1 : nil) }
  func executablePath(of pid: Int32) -> String? {
    pid == client ? "/Apps/claude.app/Contents/MacOS/claude" : "/bin/sh"
  }
}

/// Runs everything for real except a `presence` call, which is made to misbehave on request.
private struct CannotStart: Error {}

private final class PresenceBreaker: ProcessRunner, @unchecked Sendable {
  enum Mode { case works, refuses, fails, hangs, missing }
  private let real = ProcessGroupRunner(groups: ProcessGroups())
  let mode: Mode
  private let lock = NSLock()
  private var seen: [String] = []
  var arguments: [String] { lock.withLock { seen } }
  init(_ mode: Mode) { self.mode = mode }

  func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
    lock.withLock { seen += spec.arguments }
    guard spec.arguments.contains("presence") else {
      return try await real.run(spec, timeout: timeout)
    }
    switch mode {
    case .works: return try await real.run(spec, timeout: timeout)
    case .refuses:
      return ProcessResult(
        status: 1, stdout: Data(), stderr: Data(), timedOut: false, truncated: false)
    case .fails: throw CannotStart()
    case .hangs:
      return ProcessResult(
        status: 143, stdout: Data(), stderr: Data(), timedOut: true, truncated: false)
    case .missing:
      let missing = ProcessSpec(
        executable: "/nonexistent/commline", arguments: spec.arguments,
        environment: spec.environment, outputLimit: spec.outputLimit)
      return try await real.run(missing, timeout: timeout)
    }
  }
}

/// Counts the `--turn` of every report and answers it as a service would.
private final class CountingRunner: ProcessRunner, @unchecked Sendable {
  private let real = ProcessGroupRunner(groups: ProcessGroups())
  private let lock = NSLock()
  private var seen: [String] = []
  var turns: [String] { lock.withLock { seen } }

  func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
    if spec.arguments.contains("presence") {
      let turn = spec.arguments.firstIndex(of: "--turn").map { spec.arguments[$0 + 1] } ?? "?"
      lock.withLock { seen.append(turn) }
    }
    return try await real.run(spec, timeout: timeout)
  }
}

/// Everything a test starts is ended on every way out of it, a thrown error too: a child that
/// outlives a failed test would hold the pipe of `swift test` until it ends by itself.
private final class Scope: @unchecked Sendable {
  private let lock = NSLock()
  private var cleanups: [@Sendable () async -> Void] = []

  func add(_ cleanup: @escaping @Sendable () async -> Void) {
    lock.withLock { cleanups.append(cleanup) }
  }

  func close() async {
    let all = lock.withLock { () -> [@Sendable () async -> Void] in
      defer { cleanups = [] }
      return cleanups.reversed()
    }
    for cleanup in all { await cleanup() }
  }
}

private func scoped<Result>(_ body: (Scope) async throws -> Result) async throws -> Result {
  let scope = Scope()
  let result: Result
  do {
    result = try await body(scope)
  } catch {
    await scope.close()
    throw error
  }
  await scope.close()
  return result
}

private func startService(_ scope: Scope) async throws -> CommlineTestService {
  let service = try await CommlineTestService.start()
  scope.add { await service.stop() }
  return service
}

private struct World {
  let folder = TemporaryFolder()
  let service: CommlineTestService
  let alice: CommlineTestService.Agent
  let sleeper: Process
  /// The product gives a report half a second, which a slow machine can pass with nothing wrong. A
  /// test that needs the report to arrive waits for it; the one about the cut-off names the limit.
  let presenceTimeout: Duration

  var project: String { folder.file("project") }
  var config: String { folder.file("cfg/wake.json") }

  init(
    _ scope: Scope, service: CommlineTestService, alice: CommlineTestService.Agent,
    binary: String? = nil, presenceTimeout: Duration = .seconds(hangGuard)
  ) throws {
    self.presenceTimeout = presenceTimeout
    self.service = service
    self.alice = alice
    for name in ["project", "cfg", "state", "home"] {
      try FileManager.default.createDirectory(
        atPath: folder.file(name), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    }
    sleeper = Process()
    sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
    sleeper.arguments = ["600"]
    // It must not hold the output of the test process, whatever happens to the test.
    sleeper.standardInput = FileHandle.nullDevice
    sleeper.standardOutput = FileHandle.nullDevice
    sleeper.standardError = FileHandle.nullDevice
    try sleeper.run()
    let started = sleeper
    scope.add {
      started.terminate()
      await OffPool.blocking { started.waitUntilExit() }
    }
    try WakeConfigStore(path: config).update {
      $0.agents = [
        WakeBinding(
          client: .claudeCode, folder: project,
          agent: .commline(
            name: alice.name, binary: binary ?? service.commlineBinary, store: service.store,
            tokenFile: alice.tokenFile, stateDir: folder.file("state")))
      ]
    }
  }

  func end() async {
    sleeper.terminate()
    let sleeper = sleeper
    await OffPool.blocking { sleeper.waitUntilExit() }
  }

  func event(
    _ command: String, name: String, runner: any ProcessRunner, session: String = "s1",
    extra: String = "", raw: String = ""
  ) async -> HookApp.Result {
    let app = HookApp(
      home: folder.file("home"), programs: "/abs/bin", runner: runner,
      scriptTimeout: .seconds(hangGuard), channelTimeout: .seconds(hangGuard),
      presenceTimeout: presenceTimeout,
      ancestry: Tree(hook: 50, client: sleeper.processIdentifier), processID: 50)
    let input = """
      {"hook_event_name":"\(name)","session_id":"\(session)","cwd":"\(project)",\
      "transcript_path":"/t","stop_hook_active":false,"prompt":"\(extra)"\(raw)}
      """
    return await app.run(
      [command, "--client", "claude-code", "--config", config], environment: [:],
      input: { Data(input.utf8) }, commit: { true })
  }

  func reach() async throws -> (reach: String, state: String?) {
    let listed = try await service.run(["principal", "list", "--json"])
    let entries =
      try JSONSerialization.jsonObject(with: Data(listed.stdout.utf8)) as? [[String: Any]]
    let entry = try #require(entries?.first { $0["name"] as? String == alice.name }, "\(listed)")
    let session = entry["session"] as? [String: Any]
    return (entry["reach"] as? String ?? "?", session?["state"] as? String)
  }

  func mail(from sender: CommlineTestService.Agent, body: String = "b") async throws {
    let sent = try await service.run(
      ["send", "--to", alice.principalID, "--subject", "s", "--body", body], as: sender)
    try #require(sent.status == 0, "send: \(sent.stderr)")
  }
}

@Suite(.timeLimit(.minutes(10))) struct HookPresenceServiceTests {
  @Test func test_eachEvent_isSeenThroughHealth_andTurnEndOnlyWhileBusy() async throws {
    try await scoped { scope in
      let service = try await startService(scope)
      let alice = try await service.addAgent(family: "fam", name: "alice")
      let world = try World(scope, service: service, alice: alice)
      let runner = PresenceBreaker(.works)

      _ = await world.event("session-start", name: "SessionStart", runner: runner)
      let started = try await world.reach()
      _ = await world.event("prompt", name: "UserPromptSubmit", runner: runner)
      let busy = try await world.reach()
      _ = await world.event("stop", name: "Stop", runner: runner)
      let stopped = try await world.reach()
      _ = await world.event("session-end", name: "SessionEnd", runner: runner)
      let ended = try await world.reach()

      await world.end()
      #expect(started.reach == "none" && started.state == "open", "idle at start: \(started)")
      #expect(busy.reach == "turn_end" && busy.state == "open", "busy after a prompt: \(busy)")
      #expect(stopped.reach == "none" && stopped.state == "open", "idle after a stop: \(stopped)")
      #expect(ended.reach == "none" && ended.state == "ended", "ended: \(ended)")
    }
  }

  @Test func test_aStopThatForcesATurn_isTheSameWhateverHappensToTheReport() async throws {
    try await scoped { scope in
      let service = try await startService(scope)
      let alice = try await service.addAgent(family: "fam", name: "alice")
      let bob = try await service.addAgent(family: "fam", name: "bob")
      var outputs: [String: String] = [:]
      for mode in [PresenceBreaker.Mode.works, .refuses, .fails, .hangs, .missing] {
        let world = try World(scope, service: service, alice: alice)
        try await world.mail(from: bob)
        let result = await world.event("stop", name: "Stop", runner: PresenceBreaker(mode))
        await world.end()
        let text = try #require(result.output, "a turn is forced with presence \(mode)")
        #expect(result.status == 0, "status with presence \(mode)")
        outputs["\(mode)"] = String(decoding: text, as: UTF8.self)
        // The next round starts from an empty inbox, so that the count in the text is the same.
        let inbox = try await service.run(["inbox"], as: alice)
        for line in inbox.stdout.split(separator: "\n") {
          let id = String(line.split(separator: "\t").first ?? "")
          _ = try await service.run(["acknowledge", id], as: alice)
        }
      }

      // A real `commline` that takes an hour to answer a report and is as quick as ever otherwise.
      let wrapperFolder = TemporaryFolder()
      let wrapper = wrapperFolder.write(
        "commline",
        "#!/bin/sh\ncase \"$*\" in *presence*) sleep 3600 ;; esac\nexec '\(service.commlineBinary)' \"$@\"\n"
      )
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper)
      let slow = try World(
        scope, service: service, alice: alice, binary: wrapper,
        presenceTimeout: HookLimits.presenceTimeout)
      try await slow.mail(from: bob)
      let started = ContinuousClock.now
      let held = await slow.event("stop", name: "Stop", runner: PresenceBreaker(.works))
      let seconds = started.duration(to: .now)
      await slow.end()
      let slowText = String(decoding: try #require(held.output, "a turn is forced"), as: UTF8.self)
      outputs["slow"] = slowText.replacingOccurrences(of: wrapper, with: service.commlineBinary)

      #expect(
        Set(outputs.values).count == 1, "byte for byte the same output: \(outputs)")
      // The report would take an hour: the time only tells a cut-off report from a waited one.
      #expect(seconds < .seconds(hangGuard), "the slow report was cut off: \(seconds)")
    }
  }

  @Test func test_aForcedTurn_staysBusy_untilTheClientEndsIt() async throws {
    try await scoped { scope in
      let service = try await startService(scope)
      let alice = try await service.addAgent(family: "fam", name: "alice")
      let bob = try await service.addAgent(family: "fam", name: "bob")
      let world = try World(scope, service: service, alice: alice)
      let runner = PresenceBreaker(.works)
      _ = await world.event("session-start", name: "SessionStart", runner: runner)
      try await world.mail(from: bob)

      let forced = await world.event("stop", name: "Stop", runner: runner)
      let during = try await world.reach()

      await world.end()
      #expect(forced.output != nil, "the turn was forced")
      #expect(during.reach == "turn_end", "the extra turn is a busy one: \(during)")
    }
  }

  @Test func test_neitherThePromptNorTheMail_isInAnOutputALogAStateFileOrAnArgument() async throws {
    try await scoped { scope in
      let service = try await startService(scope)
      let alice = try await service.addAgent(family: "fam", name: "alice")
      let bob = try await service.addAgent(family: "fam", name: "bob")
      let world = try World(scope, service: service, alice: alice)
      let prompt = "SENTINEL-PROMPT-7f3a"
      let mail = "SENTINEL-MAIL-91c2"
      try await world.mail(from: bob, body: mail)
      let runner = PresenceBreaker(.works)

      var outputs: [String] = []
      for (command, name, extra) in [
        ("session-start", "SessionStart", ""), ("prompt", "UserPromptSubmit", prompt),
        ("stop", "Stop", ""), ("session-end", "SessionEnd", ""),
      ] {
        let result = await world.event(command, name: name, runner: runner, extra: extra)
        outputs.append(result.output.map { String(decoding: $0, as: UTF8.self) } ?? "")
      }

      var files = ""
      let walker = FileManager.default.enumerator(atPath: world.folder.path)
      while let relative = walker?.nextObject() as? String {
        let path = world.folder.file(relative)
        if let text = try? String(contentsOfFile: path, encoding: .utf8) { files += text }
      }
      await world.end()
      let everything = outputs.joined() + files + runner.arguments.joined(separator: " ")
      #expect(!everything.contains(prompt), "the prompt is nowhere")
      #expect(!everything.contains(mail), "the text of the mail is nowhere")
      #expect(outputs[2].contains("unhandled message"), "the forced turn did happen: \(outputs)")
    }
  }

  private func facadeEvent(_ world: MailWorld, _ config: String, runner: any ProcessRunner) async {
    let app = HookApp(
      home: world.home, programs: "/abs/bin", runner: runner,
      scriptTimeout: .seconds(hangGuard), channelTimeout: .seconds(hangGuard),
      presenceTimeout: .seconds(hangGuard),
      ancestry: Tree(hook: 50, client: 49), processID: 50)
    let input = """
      {"hook_event_name":"SessionStart","session_id":"s1","cwd":"\(world.project)"}
      """
    _ = await app.run(
      ["session-start", "--client", "claude-code", "--config", config], environment: [:],
      input: { Data(input.utf8) }, commit: { true })
  }

  private func bound(_ world: MailWorld, client: ClientKind = .claudeCode) throws -> String {
    let config = world.folder.file("cfg/wake.json")
    try FileManager.default.createDirectory(
      atPath: world.folder.file("cfg"), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let binding = WakeBinding(client: client, folder: world.project, agent: world.binding.agent)
    try WakeConfigStore(path: config).update { $0.agents = [binding] }
    return config
  }

  @Test func test_anAgentWithOnlyAFileMailbox_isNeverReported() async throws {
    let world = try MailWorld()
    let runner = PresenceBreaker(.works)

    await facadeEvent(world, try bound(world), runner: runner)

    #expect(
      !runner.arguments.contains("presence"),
      "nothing is sent for a file-only agent: \(runner.arguments)")
    #expect(!runner.arguments.isEmpty, "the settings script was asked, so the agent was looked at")
    let log = world.folder.read("cfg/hook-events.jsonl") ?? ""
    #expect(log.contains("no commline channel"), "the entry that reports nothing says why: \(log)")
  }

  @Test func test_aFacadeAgentWhoseSettingsGiveACommlineChannel_isReported() async throws {
    try await scoped { scope in
      let service = try await startService(scope)
      let alice = try await service.addAgent(family: "fam", name: "alice")
      let world = try MailWorld()
      try world.addCommline(service, as: alice)
      let runner = PresenceBreaker(.works)

      await facadeEvent(world, try bound(world), runner: runner)

      #expect(
        runner.arguments.contains("presence") && runner.arguments.contains("--client-pid"),
        "the session is reported through the channel of the settings: \(runner.arguments)")
    }
  }

  // MARK: - Findings of the second gate

  @Test func test_aCompactionInTheMiddleOfATurn_keepsTheSessionBusy() async throws {
    try await scoped { scope in
      let service = try await startService(scope)
      let alice = try await service.addAgent(family: "fam", name: "alice")
      let world = try World(scope, service: service, alice: alice)
      let runner = PresenceBreaker(.works)
      _ = await world.event("prompt", name: "UserPromptSubmit", runner: runner)

      _ = await world.event(
        "session-start", name: "SessionStart", runner: runner, raw: #","source":"compact""#)
      let after = try await world.reach()

      await world.end()
      #expect(after.reach == "turn_end", "still mid-turn: \(after)")
    }
  }

  @Test(arguments: ["Interrupt", "StopFailure"])
  func test_aTurnThatEndsWithoutAStop_isNoLongerBusy(event: String) async throws {
    try await scoped { scope in
      let service = try await startService(scope)
      let alice = try await service.addAgent(family: "fam", name: "alice")
      let world = try World(scope, service: service, alice: alice)
      let runner = PresenceBreaker(.works)
      _ = await world.event("prompt", name: "UserPromptSubmit", runner: runner)
      let busy = try await world.reach()

      let result = await world.event("turn-ended", name: event, runner: runner)
      let after = try await world.reach()

      await world.end()
      #expect(busy.reach == "turn_end", "busy first: \(busy)")
      #expect(result.output == nil && result.status == 0, "prints nothing")
      #expect(after.reach == "none" && after.state == "open", "idle after \(event): \(after)")
    }
  }

  private func stopsAfter(
    _ prepare: (CommlineTestService, World, CommlineTestService.Agent) async throws -> Void
  ) async throws -> [[String]] {
    return try await scoped { scope in
      let service = try await startService(scope)
      let alice = try await service.addAgent(family: "fam", name: "alice")
      let bob = try await service.addAgent(family: "fam", name: "bob")
      let world = try World(scope, service: service, alice: alice)
      try await world.mail(from: bob)
      _ = await world.event("stop", name: "Stop", runner: PresenceBreaker(.works))
      try await prepare(service, world, bob)
      let counting = CountingRunner()
      let before = counting.turns.count
      let second = await world.event("stop", name: "Stop", runner: counting)
      await world.end()
      return [
        counting.turns.dropFirst(before).map { $0 }, [second.output == nil ? "silent" : "forced"],
      ]
    }
  }

  @Test func test_aStopWithMailTheSessionKnows_makesOneReport_idle() async throws {
    let seen = try await stopsAfter { _, _, _ in }

    #expect(seen == [["idle"], ["silent"]], "one report, nothing forced: \(seen)")
  }

  @Test func test_aStopWithNewMail_makesOneReport_busy() async throws {
    let seen = try await stopsAfter { _, world, bob in try await world.mail(from: bob) }

    #expect(seen == [["busy"], ["forced"]], "one report, a turn forced: \(seen)")
  }

  @Test func test_aStopAtTheCeiling_makesOneReport_idle() async throws {
    try await scoped { scope in
      let service = try await startService(scope)
      let alice = try await service.addAgent(family: "fam", name: "alice")
      let bob = try await service.addAgent(family: "fam", name: "bob")
      let world = try World(scope, service: service, alice: alice)
      for _ in 0..<HookLimits.blocksPerHour {
        try await world.mail(from: bob)
        let forced = await world.event("stop", name: "Stop", runner: PresenceBreaker(.works))
        try #require(forced.output != nil, "a turn is forced below the ceiling")
      }
      try await world.mail(from: bob)
      let counting = CountingRunner()

      let held = await world.event("stop", name: "Stop", runner: counting)

      await world.end()
      #expect(held.output == nil, "the ceiling forces nothing")
      #expect(counting.turns == ["idle"], "one report, idle: \(counting.turns)")
    }
  }

  @Test func test_aClientWithoutPresence_doesNotAskForTheSettingsScript() async throws {
    let world = try MailWorld()
    let config = try bound(world, client: .qwenCode)
    let runner = PresenceBreaker(.works)
    let app = HookApp(
      home: world.home, programs: "/abs/bin", runner: runner,
      scriptTimeout: .seconds(hangGuard), channelTimeout: .seconds(hangGuard),
      presenceTimeout: .seconds(hangGuard),
      ancestry: Tree(hook: 50, client: 49), processID: 50)
    let input = """
      {"hook_event_name":"UserPromptSubmit","session_id":"s1","cwd":"\(world.project)"}
      """

    _ = await app.run(
      ["prompt", "--client", "qwen-code", "--config", config], environment: [:],
      input: { Data(input.utf8) }, commit: { true })

    #expect(runner.arguments.isEmpty, "no script, no report: \(runner.arguments)")
  }
}
