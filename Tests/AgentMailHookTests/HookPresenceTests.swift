import AgentMailAdapters
import AgentMailApplication
import AgentMailHook
import AgentMailTestSupport
import Foundation
import Testing

private struct FakeTree: ProcessAncestry {
  let table: [Int32: (parent: Int32, path: String)]
  func parent(of pid: Int32) -> Int32? { table[pid]?.parent }
  func executablePath(of pid: Int32) -> String? { table[pid]?.path }
}

final class RecordingRunner: ProcessRunner, @unchecked Sendable {
  enum Behaviour { case succeeds, timesOut, fails, throwsError }
  struct Broken: Error {}
  private let lock = NSLock()
  private var specs: [ProcessSpec] = []
  var behaviour = Behaviour.succeeds
  var calls: [ProcessSpec] { lock.withLock { specs } }

  func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
    lock.withLock { specs.append(spec) }
    switch behaviour {
    case .succeeds:
      return ProcessResult(
        status: 0, stdout: Data(), stderr: Data(), timedOut: false, truncated: false)
    case .timesOut:
      return ProcessResult(
        status: 143, stdout: Data(), stderr: Data(), timedOut: true, truncated: false)
    case .fails:
      return ProcessResult(
        status: 3, stdout: Data(), stderr: Data(), timedOut: false, truncated: false)
    case .throwsError: throw Broken()
    }
  }
}

private struct Setup {
  let folder = TemporaryFolder()
  let runner = RecordingRunner()
  var tree = FakeTree(table: [
    50: (49, "/bin/sh"), 49: (48, "/Apps/claude.app/Contents/MacOS/claude"),
    48: (1, "/sbin/launchd"),
  ])
  var project: String { folder.file("project") }
  var config: String { folder.file("cfg/wake.json") }
  var generalLog: String { folder.read("cfg/hook-events.jsonl") ?? "" }

  init(fileOnly: Bool = false) throws {
    for name in ["project", "cfg", "state", "home"] {
      try FileManager.default.createDirectory(
        atPath: folder.file(name), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    }
    try WakeConfigStore(path: config).update {
      $0.agents = [
        WakeBinding(
          client: .claudeCode, folder: project,
          agent: .commline(
            name: "alice", binary: "/abs/commline", store: "/abs/store", tokenFile: "/abs/token",
            stateDir: folder.file("state")))
      ]
    }
  }

  func run(
    _ command: String, event: String, extra: String = "", environment: [String: String] = [:],
    session: String = "s1"
  ) async -> HookApp.Result {
    let app = HookApp(
      home: folder.file("home"), programs: "/abs/bin", runner: runner,
      ancestry: tree, processID: 50)
    let input = """
      {"hook_event_name":"\(event)","session_id":"\(session)","cwd":"\(project)",\
      "transcript_path":"/t"\(extra)}
      """
    return await app.run(
      [command, "--client", "claude-code", "--config", config], environment: environment,
      input: { Data(input.utf8) }, commit: { true })
  }
}

struct HookPresenceTests {
  private func expected(state: String, turn: String, pid: Bool) -> [String] {
    [
      "--store", "/abs/store", "--token-file", "/abs/token", "presence", "report", "--client",
      "claude-code", "--coverage", "turn_end", "--session-id", "s1", "--state", state, "--turn",
      turn,
    ] + (pid ? ["--client-pid", "49"] : [])
  }

  @Test func test_eachEvent_reportsItsStateAndPrintsNothing() async throws {
    let setup = try Setup()
    let events = [
      ("session-start", "SessionStart", "open", "idle", true),
      ("prompt", "UserPromptSubmit", "open", "busy", true),
      ("session-end", "SessionEnd", "ended", "idle", false),
    ]
    for (command, name, _, _, _) in events {
      let result = await setup.run(command, event: name)
      #expect(result.status == 0 && result.output == nil, "\(command) prints nothing")
    }
    #expect(
      setup.runner.calls.map(\.arguments)
        == events.map { expected(state: $0.2, turn: $0.3, pid: $0.4) },
      "the exact arguments of each report")
  }

  @Test func test_noReport_everyAsksToBeNotified() async throws {
    let setup = try Setup()
    _ = await setup.run("prompt", event: "UserPromptSubmit")
    #expect(
      setup.runner.calls.allSatisfy { !$0.arguments.contains("--notify") },
      "nothing in this release notifies")
  }

  @Test func test_withoutAnIdentifiedClient_nothingIsReportedAndOneLineIsLogged() async throws {
    var setup = try Setup()
    setup.tree = FakeTree(table: [50: (49, "/bin/sh"), 49: (1, "/usr/local/bin/node")])
    let first = await setup.run("prompt", event: "UserPromptSubmit")
    _ = await setup.run("prompt", event: "UserPromptSubmit")

    #expect(first.status == 0 && first.output == nil, "silent and successful")
    #expect(setup.runner.calls.isEmpty, "no open report without a client process")
    #expect(
      setup.generalLog.components(separatedBy: "\n").filter {
        $0.contains("no process of the client")
      }
      .count == 1,
      "the same cause is logged once an hour")
  }

  @Test(arguments: [
    RecordingRunner.Behaviour.timesOut, .fails, .throwsError,
  ])
  func test_aReportThatFails_changesNothingAndIsLogged(behaviour: RecordingRunner.Behaviour)
    async throws
  {
    let setup = try Setup()
    setup.runner.behaviour = behaviour
    let result = await setup.run("session-start", event: "SessionStart")

    #expect(result.status == 0 && result.output == nil, "\(behaviour)")
    #expect(
      setup.generalLog.contains("not reported"), "the failure is in the log: \(setup.generalLog)")
  }

  @Test func test_theEnvironmentSwitch_turnsReportingOff() async throws {
    let setup = try Setup()
    let result = await setup.run(
      "prompt", event: "UserPromptSubmit", environment: ["AGENT_MAIL_HOOK": "off"])

    #expect(result.output == nil && setup.runner.calls.isEmpty, "nothing is run")
  }

  @Test func test_aFolderThatIsNotBound_isNotReported() async throws {
    let setup = try Setup()
    let app = HookApp(
      home: setup.folder.file("home"), programs: "/abs/bin", runner: setup.runner,
      ancestry: setup.tree, processID: 50)
    let input = #"{"hook_event_name":"SessionStart","session_id":"s1","cwd":"/elsewhere"}"#
    _ = await app.run(
      ["session-start", "--client", "claude-code", "--config", setup.config], environment: [:],
      input: { Data(input.utf8) }, commit: { true })

    #expect(setup.runner.calls.isEmpty, "the folder rule applies")
  }

  @Test func test_thePromptText_isInNoArgumentAndNoLog() async throws {
    let setup = try Setup()
    let secret = "SENTINEL-the-person-typed-this"
    _ = await setup.run("prompt", event: "UserPromptSubmit", extra: #","prompt":"\#(secret)""#)

    #expect(
      !setup.runner.calls.flatMap(\.arguments).joined().contains(secret), "not in a child argument")
    #expect(!setup.generalLog.contains(secret), "not in the log")
  }

  @Test(arguments: ["qwen-code", "copilot-cli"])
  func test_aClientWithoutAnExecutableName_reportsNothingAndSaysWhy(client: String) async throws {
    let setup = try Setup()
    try WakeConfigStore(path: setup.config).update {
      $0.agents = [
        WakeBinding(
          client: ClientKind(rawValue: client) ?? .claudeCode, folder: setup.project,
          agent: .commline(
            name: "alice", binary: "/abs/commline", store: "/abs/store", tokenFile: "/abs/token",
            stateDir: setup.folder.file("state")))
      ]
    }
    let app = HookApp(
      home: setup.folder.file("home"), programs: "/abs/bin", runner: setup.runner,
      ancestry: setup.tree, processID: 50)
    for (command, name) in [("session-start", "SessionStart"), ("session-end", "SessionEnd")] {
      let input =
        #"{"hook_event_name":"\#(name)","session_id":"s1","sessionId":"s1","cwd":"\#(setup.project)"}"#
      let copilot = #"{"sessionId":"s1","cwd":"\#(setup.project)"}"#
      _ = await app.run(
        [command, "--client", client, "--config", setup.config], environment: [:],
        input: { Data((client == "copilot-cli" ? copilot : input).utf8) }, commit: { true })
    }

    #expect(setup.runner.calls.isEmpty, "\(client): not even an end report")
    #expect(
      setup.generalLog.contains("presence is not supported for this client"),
      "\(client): \(setup.generalLog)")
  }

  @Test func test_aStopWithoutItsLoopGuard_stillTakesTheBusyReportBack() async throws {
    var setup = try Setup()
    setup.tree = FakeTree(table: [
      50: (49, "/bin/sh"), 49: (48, "/opt/bin/codex"), 48: (1, "/sbin/launchd"),
    ])
    try WakeConfigStore(path: setup.config).update {
      $0.agents = [
        WakeBinding(
          client: .codex, folder: setup.project,
          agent: .commline(
            name: "alice", binary: "/abs/commline", store: "/abs/store", tokenFile: "/abs/token",
            stateDir: setup.folder.file("state")))
      ]
    }
    let app = HookApp(
      home: setup.folder.file("home"), programs: "/abs/bin", runner: setup.runner,
      ancestry: setup.tree, processID: 50)
    let input = #"{"hook_event_name":"Stop","session_id":"s1","cwd":"\#(setup.project)"}"#

    let result = await app.run(
      ["stop", "--client", "codex", "--config", setup.config], environment: [:],
      input: { Data(input.utf8) }, commit: { true })

    #expect(result.output == nil, "no turn is forced")
    #expect(
      setup.runner.calls.map(\.arguments).last?.contains("idle") == true,
      "the prompt's busy report is taken back: \(setup.runner.calls.map(\.arguments))")
  }
}
