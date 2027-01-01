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
  var tree: FakeTree
  var project: String { folder.file("project") }
  /// A real program the caller owns: a report runs only a `commline` that passes the trust checks.
  var binary: String { folder.file("bin/commline") }
  var config: String { folder.file("cfg/wake.json") }
  var generalLog: String { folder.read("cfg/hook-events.jsonl") ?? "" }

  init(fileOnly: Bool = false, client: ClientKind = .claudeCode, binaryMode: Int = 0o700) throws {
    let program = client == .codex ? "/a/codex" : "/Apps/claude.app/Contents/MacOS/claude"
    tree = FakeTree(table: [
      50: (49, "/bin/sh"), 49: (48, program), 48: (1, "/sbin/launchd"),
    ])
    for name in ["project", "cfg", "state", "home", "bin"] {
      try FileManager.default.createDirectory(
        atPath: folder.file(name), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    }
    FileManager.default.createFile(
      atPath: binary, contents: Data("#!/bin/sh\n".utf8),
      attributes: [.posixPermissions: binaryMode])
    // `createFile` applies the umask; the mode of the test is the mode asked for.
    try FileManager.default.setAttributes([.posixPermissions: binaryMode], ofItemAtPath: binary)
    try WakeConfigStore(path: config).update {
      $0.agents = [
        WakeBinding(
          client: client, folder: project,
          agent: .commline(
            name: "alice", binary: binary, store: "/abs/store", tokenFile: "/abs/token",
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

  private func facts(_ call: ProcessSpec) -> [String] {
    Array(call.arguments.drop { $0 != "--client-pid" }.dropFirst(2))
  }

  @Test func test_anEndedTurn_saysHowItEnded_whatRunsBehindIt_andWhetherPermissionsAreAsked()
    async throws
  {
    let setup = try Setup()
    let asked = #","permission_mode":"auto","background_tasks":[]"#
    let skipped =
      #","permission_mode":"bypassPermissions","background_tasks":[{"command":"SECRET"}]"#
    _ = await setup.run("stop", event: "Stop", extra: #","stop_hook_active":true"# + asked)
    _ = await setup.run("stop", event: "Stop", extra: #","stop_hook_active":true"# + skipped)
    _ = await setup.run("turn-ended", event: "Interrupt")
    _ = await setup.run("turn-ended", event: "StopFailure")

    #expect(
      setup.runner.calls.map(facts) == [
        ["--end", "finished", "--background", "none", "--permissions", "asked"],
        ["--end", "finished", "--background", "some", "--permissions", "skipped"],
        ["--end", "interrupted", "--background", "unknown", "--permissions", "unknown"],
        ["--end", "failed", "--background", "unknown", "--permissions", "unknown"],
      ], "one set of facts for each report")
    #expect(
      !setup.runner.calls.flatMap(\.arguments).joined().contains("SECRET"),
      "of a background task only the count is taken")
  }

  @Test(arguments: [
    ("default", "asked"), ("acceptEdits", "asked"), ("auto", "asked"), ("dontAsk", "asked"),
    ("bypassPermissions", "skipped"), ("plan", "unknown"), ("manual", "unknown"),
  ])
  func test_eachPermissionMode_isAskedSkippedOrUnknown(mode: String, said: String) async throws {
    let setup = try Setup()
    _ = await setup.run(
      "prompt", event: "UserPromptSubmit", extra: #","permission_mode":"\#(mode)""#)

    #expect(
      setup.runner.calls.map(facts) == [["--background", "unknown", "--permissions", said]],
      "\(mode); a running turn has no end")
  }

  @Test func test_aBackgroundListThatIsNoList_isUnknown() async throws {
    let setup = try Setup()
    _ = await setup.run(
      "stop", event: "Stop", extra: #","stop_hook_active":true,"background_tasks":0"#)

    #expect(
      setup.runner.calls.map(facts) == [
        ["--end", "finished", "--background", "unknown", "--permissions", "unknown"]
      ], "nothing is guessed")
  }

  @Test func test_theAddressOfTheInbox_goesToCommlineInItsEnvironmentAlone() async throws {
    let setup = try Setup()
    _ = await setup.run(
      "session-start", event: "SessionStart",
      environment: [
        "CLAUDE_CODE_MESSAGING_SOCKET": "/tmp/SENTINEL-address",
        "CLAUDE_CODE_MESSAGING_TOKEN": "SENTINEL-token", "HOME": "/x",
      ])

    #expect(
      setup.runner.calls.map(\.environment) == [
        [
          "PATH": "/usr/bin:/bin", "LC_ALL": "C",
          "CLAUDE_CODE_MESSAGING_SOCKET": "/tmp/SENTINEL-address",
        ]
      ], "the address and no other variable, never the token")
    let said = setup.runner.calls.flatMap(\.arguments).joined() + setup.generalLog
    #expect(!said.contains("SENTINEL"), "in no argument and no log: \(said)")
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
    let unsaid = ["--background", "unknown", "--permissions", "unknown"]
    #expect(
      setup.runner.calls.map(\.arguments)
        == events.map { expected(state: $0.2, turn: $0.3, pid: $0.4) + ($0.4 ? unsaid : []) },
      "the exact arguments of each report")
  }

  @Test func test_aCommlineThatOthersCanWrite_isNotRunByAReport() async throws {
    let setup = try Setup(binaryMode: 0o775)

    let result = await setup.run("session-start", event: "SessionStart")

    #expect(result.status == 0 && result.output == nil, "the hook still ends quietly")
    #expect(setup.runner.calls.isEmpty, "a program that others can write is not run")
    #expect(
      setup.generalLog.contains("not reported") && setup.generalLog.contains("commline.binary"),
      "the refusal is logged: \(setup.generalLog)")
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
            name: "alice", binary: setup.binary, store: "/abs/store", tokenFile: "/abs/token",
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
            name: "alice", binary: setup.binary, store: "/abs/store", tokenFile: "/abs/token",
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

  // MARK: - Compaction and turns that end without a stop

  @Test func test_aSessionStartByCompaction_reportsNothing() async throws {
    let setup = try Setup()
    let result = await setup.run(
      "session-start", event: "SessionStart", extra: #","source":"compact""#)

    #expect(result.status == 0 && result.output == nil, "prints nothing")
    #expect(setup.runner.calls.isEmpty, "the state before the compaction stays")
  }

  @Test(arguments: [
    #","source":"startup""#, #","source":"resume""#, "", #","source":5"#, #","source":null"#,
  ])
  func test_anyOtherSessionStart_isReportedAsBefore(extra: String) async throws {
    let setup = try Setup()
    _ = await setup.run("session-start", event: "SessionStart", extra: extra)

    #expect(setup.runner.calls.count == 1, "reported: \(extra)")
  }

  @Test(arguments: [
    ("claude-code", "Interrupt"), ("claude-code", "StopFailure"), ("codex", "Interrupt"),
  ])
  func test_aTurnThatEndedWithoutAStop_isReportedIdle(client: String, event: String) async throws {
    var setup = try Setup()
    let name = client == "codex" ? "codex" : "claude"
    setup.tree = FakeTree(table: [50: (49, "/bin/sh"), 49: (1, "/a/\(name)")])
    try WakeConfigStore(path: setup.config).update {
      $0.agents = [
        WakeBinding(
          client: ClientKind(rawValue: client) ?? .claudeCode, folder: setup.project,
          agent: .commline(
            name: "alice", binary: setup.binary, store: "/abs/store", tokenFile: "/abs/token",
            stateDir: setup.folder.file("state")))
      ]
    }
    let app = HookApp(
      home: setup.folder.file("home"), programs: "/abs/bin", runner: setup.runner,
      ancestry: setup.tree, processID: 50)
    let secrets = ["error", "error_details", "last_assistant_message", "reason"]
      .map { #","\#($0)":"SENTINEL-\#($0)""# }.joined()
    let input =
      #"{"hook_event_name":"\#(event)","session_id":"s1","cwd":"\#(setup.project)"\#(secrets)}"#

    let result = await app.run(
      ["turn-ended", "--client", client, "--config", setup.config], environment: [:],
      input: { Data(input.utf8) }, commit: { true })

    #expect(result.status == 0 && result.output == nil, "prints nothing, forces nothing")
    let end = event == "Interrupt" ? "interrupted" : "failed"
    let facts =
      client == "claude-code"
      ? ["--end", end, "--background", "unknown", "--permissions", "unknown"] : []
    #expect(
      setup.runner.calls.map(\.arguments).map { Array($0.dropFirst(4)) }
        == [
          [
            "presence", "report", "--client", client, "--coverage", "turn_end", "--session-id",
            "s1",
            "--state", "open", "--turn", "idle", "--client-pid", "49",
          ] + facts
        ], "open, idle: \(setup.runner.calls.map(\.arguments))")
    let everything = setup.runner.calls.flatMap(\.arguments).joined() + setup.generalLog
    #expect(!everything.contains("SENTINEL"), "nothing of the failure text is passed on or logged")
  }

  /// The cause is part of the claim: a client that is bound and has its program in the tree
  /// would be reported if the event were accepted, so silence can only come from the refusal.
  @Test(arguments: [
    ("codex", "StopFailure", "the input is not for the Interrupt event"),
    ("claude-code", "Stop", "the input is not for the Interrupt or StopFailure event"),
    ("claude-code", "SessionEnd", "the input is not for the Interrupt or StopFailure event"),
    ("qwen-code", "Interrupt", "this client has no turn-ended event"),
    ("copilot-cli", "Interrupt", "this client has no turn-ended event"),
  ])
  func test_anEventOutsideTheClosedListOfTheClient_isRefusedAndNothingIsReported(
    client: String, event: String, cause: String
  ) async throws {
    let kind = try #require(ClientKind(rawValue: client), "a known client")
    let setup = try Setup(client: kind)
    let app = HookApp(
      home: setup.folder.file("home"), programs: "/abs/bin", runner: setup.runner,
      ancestry: setup.tree, processID: 50)
    let input =
      #"{"hook_event_name":"\#(event)","session_id":"s1","sessionId":"s1","cwd":"\#(setup.project)"}"#

    let result = await app.run(
      ["turn-ended", "--client", client, "--config", setup.config], environment: [:],
      input: { Data(input.utf8) }, commit: { true })

    #expect(result.status == 0 && result.output == nil, "silent")
    #expect(setup.runner.calls.isEmpty, "\(client) \(event) is not a turn that ended")
    #expect(setup.generalLog.contains(cause), "the log names the cause: \(setup.generalLog)")
  }

  @Test func test_aMissingSessionID_namesTheFieldOfTheClient() {
    let data = Data(#"{"cwd":"/a"}"#.utf8)
    do {
      _ = try HookInput.event(data, event: .prompt, client: .copilotCli)
      Issue.record("accepted")
    } catch {
      #expect("\(error)".contains("sessionId"), "\(error)")
    }
    do {
      _ = try HookInput.event(
        Data(#"{"sessionId":"-x","cwd":"/a"}"#.utf8), event: .prompt, client: .copilotCli)
      Issue.record("accepted")
    } catch {
      #expect(
        "\(error)".contains("sessionId"), "the fault names the field of this client: \(error)")
    }
  }
}
