import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import AgentMailHook
import AgentMailTestSupport
import Foundation
import Testing

private struct Run {
  let status: Int32
  let out: String
  let err: String
}

private final class Harness: @unchecked Sendable {
  let world: MailWorld
  var environment: [String: String] = [:]
  var inTime = true
  var input: (@Sendable () throws -> Data)?

  init() throws { world = try MailWorld() }

  var config: String { world.folder.file("cfg/wake.json") }

  func run(_ arguments: [String], input: String = "") async -> Run {
    let app = HookApp(
      home: world.home, programs: "/abs/bin",
      runner: ProcessGroupRunner(groups: ProcessGroups()),
      // The budgets of the program are too tight for a suite that runs everything at once.
      scriptTimeout: .seconds(hangGuard), channelTimeout: .seconds(hangGuard),
      personTimeout: .seconds(hangGuard))
    let result = await app.run(
      arguments, environment: environment, input: self.input ?? { Data(input.utf8) },
      commit: { [inTime] in inTime })
    return Run(
      status: result.status, out: String(decoding: result.output ?? Data(), as: UTF8.self),
      err: result.complaints.joined(separator: "\n"))
  }

  func bind(_ extra: [String] = ["--as", "alice", "--state-dir", "STATE"]) async -> Run {
    await run(
      ["bind", "--config", config, "--client", "claude-code", "--folder", world.project]
        + extra.map { $0 == "STATE" ? world.stateDir : $0 })
  }

  /// A `bind` a test builds on: it has to have worked.
  func prepare(sourceLocation: SourceLocation = #_sourceLocation) async {
    let bound = await bind()
    #expect(bound.status == 0, "bind: \(bound.err)", sourceLocation: sourceLocation)
  }

  func stop(
    session: String = "s1", directory: String? = nil, active: Bool = false,
    client: String = "claude-code"
  ) async -> Run {
    let input = """
      {"hook_event_name":"Stop","session_id":"\(session)","cwd":"\(directory ?? world.project)",\
      "transcript_path":"/t","stop_hook_active":\(active),\
      "last_assistant_message":"SENTINEL-answer"}
      """
    return await run(["stop", "--client", client, "--config", config], input: input)
  }

  var generalLog: String { world.folder.read("cfg/hook-events.jsonl") ?? "" }
}

struct HookStopTests {
  private let harness: Harness

  init() throws { harness = try Harness() }

  private func boundWithMail() async throws {
    let bound = await harness.bind()
    #expect(bound.status == 0, "\(bound.err)")
    try harness.world.deliver("SENTINEL-subject", body: "SENTINEL-body")
  }

  @Test func test_stop_withUnhandledMail_blocksOnce() async throws {
    try await boundWithMail()

    let first = await harness.stop()
    let second = await harness.stop()

    #expect(first.status == 0 && second.status == 0, "never a failure")
    #expect(first.out.contains("\"decision\":\"block\""), "\(first.out) \(first.err)")
    #expect(first.out.contains("1 unhandled message(s) for alice"), "\(first.out)")
    #expect(first.out.contains("Then arm your waiter"), "Claude Code, no waiter runs")
    #expect(!first.out.contains("SENTINEL"), "no mail text")
    #expect(second.out.isEmpty, "the same mail again: \(second.out)")
  }

  @Test func test_stop_withoutMail_isSilent() async throws {
    await harness.prepare()

    let result = await harness.stop()

    #expect(result.status == 0 && result.out.isEmpty, "\(result)")
    #expect(harness.generalLog.isEmpty, "nothing to say: \(harness.generalLog)")
  }

  @Test func test_stop_whileAStopHookIsActive_isSilent() async throws {
    try await boundWithMail()

    #expect(await harness.stop(active: true).out.isEmpty, "never twice in a row")
    #expect(!(await harness.stop().out).isEmpty, "and the mail was not marked as announced")
  }

  @Test func test_stop_withTheOffSwitch_isSilent() async throws {
    try await boundWithMail()
    harness.environment = ["AGENT_MAIL_HOOK": "off"]

    #expect(await harness.stop().out.isEmpty, "off")
  }

  @Test func test_stop_inAnotherFolderOrForAnotherClient_isSilent() async throws {
    try await boundWithMail()
    let child = harness.world.folder.file("project/child")
    try FileManager.default.createDirectory(atPath: child, withIntermediateDirectories: true)

    #expect(await harness.stop(directory: child).out.isEmpty, "a child folder")
    #expect(await harness.stop(client: "codex").out.isEmpty, "not bound for Codex")
  }

  @Test func test_stop_afterTheDeadline_saysNothingAndRecordsNothing() async throws {
    try await boundWithMail()
    harness.inTime = false

    #expect(await harness.stop().out.isEmpty, "too late")
    harness.inTime = true
    #expect(!(await harness.stop().out).isEmpty, "not marked as announced")
  }

  @Test func test_stop_withBadInput_isSilentAndLogged() async throws {
    await harness.prepare()

    let result = await harness.run(
      ["stop", "--client", "claude-code", "--config", harness.config], input: "SENTINEL{")

    #expect(result.status == 0 && result.out.isEmpty, "\(result)")
    #expect(harness.generalLog.contains("hook_skipped"), "logged")
    #expect(!harness.generalLog.contains("SENTINEL"), "without the input")
  }

  @Test func test_stop_withABrokenConfig_saysSoOnStderr() async throws {
    await harness.prepare()
    harness.world.folder.write("cfg/wake.json", "{")

    let result = await harness.stop()

    #expect(result.status == 0 && result.out.isEmpty, "\(result)")
    #expect(result.err.contains("wake.json"), "\(result.err)")
  }

  @Test func test_stop_whenTheStateCannotBeWritten_isSilentAndLogged() async throws {
    try await boundWithMail()
    let hook = "\(harness.world.stateDir)/hook"
    try FileManager.default.createDirectory(
      atPath: hook, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: hook)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook)
    }

    let result = await harness.stop()

    #expect(result.status == 0 && result.out.isEmpty, "no record, no forced turn: \(result.out)")
    #expect(harness.generalLog.contains("state"), "\(harness.generalLog)")
  }

  @Test func test_theLogNamesTheAgentAndWhyItsSettingsDidNotCount() async throws {
    try await boundWithMail()
    _ = await harness.stop(session: "warm")
    try harness.world.script("exit 7")

    _ = await harness.stop()

    let log = harness.generalLog
    #expect(log.contains("alice"), "whose turn was not forced: \(log)")
    #expect(log.contains("exited 7"), "and the cause the loader found: \(log)")
  }

  @Test func test_theLogSaysWhatIsWrongWithTheState() async throws {
    try await boundWithMail()
    let hook = "\(harness.world.stateDir)/hook"
    try FileManager.default.createDirectory(
      atPath: hook, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    harness.world.folder.write("state/hook/agent.json", "{")
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: "\(hook)/agent.json")

    _ = await harness.stop()

    #expect(harness.generalLog.contains("set aside"), "\(harness.generalLog)")
  }

  @Test func test_stop_withABrokenOrMissingConfig_logsWhich() async throws {
    let missing = await harness.stop()
    #expect(missing.out.isEmpty, "\(missing)")
    #expect(harness.generalLog.contains("does not exist"), "\(harness.generalLog)")

    await harness.prepare()
    harness.world.folder.write("cfg/wake.json", "{")
    _ = await harness.stop()

    #expect(harness.generalLog.contains("not usable: "), "with the cause: \(harness.generalLog)")
  }

  @Test(arguments: ["", ",\"stop_hook_active\":\"false\""])
  func test_stop_withoutAClearActiveFlag_isSilentAndLogged(field: String) async throws {
    try await boundWithMail()
    let input = """
      {"hook_event_name":"Stop","session_id":"s1","cwd":"\(harness.world.project)",\
      "transcript_path":"/t"\(field)}
      """

    let result = await harness.run(
      ["stop", "--client", "codex", "--config", harness.config], input: input)
    let bound = await harness.run(
      ["stop", "--client", "claude-code", "--config", harness.config], input: input)

    #expect(result.out.isEmpty && bound.out.isEmpty, "no block: \(result) \(bound)")
    #expect(harness.generalLog.contains("stop_hook_active"), "\(harness.generalLog)")
  }

  @Test func test_stop_withOversizedInput_logsTheLimit() async throws {
    let file = harness.world.folder.file("input")
    harness.world.folder.write("input", "0123456789")
    harness.input = {
      let descriptor = open(file, O_RDONLY)
      defer { close(descriptor) }
      return try BoundedInput.read(descriptor, limit: 4)
    }

    _ = await harness.stop()

    #expect(harness.generalLog.contains("over 4 bytes"), "\(harness.generalLog)")
  }

  @Test func test_aLedgerLineThatCannotBeRead_isLoggedAndNamedByCheck() async throws {
    try await boundWithMail()
    harness.world.folder.write("state/ledger.jsonl", "not json\n")

    let stopped = await harness.stop()
    let checked = await harness.run([
      "check", "--config", harness.config, "--client", "claude-code", "--folder",
      harness.world.project,
    ])

    #expect(!stopped.out.isEmpty, "the mail still counts: \(stopped)")
    #expect(harness.generalLog.contains("1 line(s)"), "\(harness.generalLog)")
    #expect(checked.status == 0 && checked.err.contains("1 line(s)"), "\(checked)")
  }

  /// A client's `cwd` follows the session's `cd`, and `check` still shows the folder as bound.
  @Test func test_stop_belowTheBoundFolder_isSilentAndLogged() async throws {
    try await boundWithMail()
    let below = "\(harness.world.project)/Sources/deep"
    try FileManager.default.createDirectory(atPath: below, withIntermediateDirectories: true)

    let outside = await harness.stop(directory: harness.world.folder.file("box"))
    #expect(outside.out.isEmpty && harness.generalLog.isEmpty, "not ours: \(harness.generalLog)")
    let result = await harness.stop(directory: below)

    #expect(result.status == 0 && result.out.isEmpty, "exact folder only: \(result)")
    #expect(harness.generalLog.contains("below the folder bound to alice"), "\(harness.generalLog)")
  }

  @Test func test_stop_whenTheMailCannotBeCounted_isSilentAndLogged() async throws {
    try await boundWithMail()
    try harness.world.script("exit 1")

    #expect(await harness.stop().out.isEmpty, "no block on a doubt")
    #expect(harness.generalLog.contains("hook_skipped"), "\(harness.generalLog)")
  }

  @Test(arguments: [
    [], ["stop"], ["stop", "--client", "cursor", "--config", "/c"],
    ["stop", "--client", "codex", "--config", "relative"], ["nothing"],
    ["stop", "--client", "codex", "--config", "/c", "--more"],
  ])
  func test_wrongCommandLine_isStatusOne(arguments: [String]) async {
    let result = await harness.run(arguments)

    #expect(result.status == 1 && result.out.isEmpty && !result.err.isEmpty, "\(result)")
  }
}

struct HookBindTests {
  private let harness: Harness

  init() throws { harness = try Harness() }

  @Test func test_bind_writesTheEntry_andUnbindRemovesIt() async throws {
    let bound = await harness.bind()

    let entry = try WakeConfigStore(path: harness.config).load()?.agents
    #expect(bound.status == 0 && entry?.count == 1, "\(bound.err)")
    let gone = await harness.run([
      "unbind", "--config", harness.config, "--client", "claude-code", "--folder",
      harness.world.project,
    ])
    #expect(gone.status == 0, "\(gone.err)")
    #expect(try WakeConfigStore(path: harness.config).load()?.agents.isEmpty == true, "removed")
  }

  @Test func test_bind_refusesTheHomeFolderUnderItsOtherSpelling() async throws {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    let real = try #require(realpath(harness.world.home, &buffer).map { String(cString: $0) })
    let other = "/System/Volumes/Data\(real)"
    try #require(FileManager.default.fileExists(atPath: other), "a data volume path")

    let result = await harness.run([
      "bind", "--config", harness.config, "--client", "claude-code", "--folder", other, "--as",
      "alice", "--state-dir", harness.world.stateDir,
    ])

    #expect(result.status == 1 && result.err.contains("too wide"), "\(result)")
  }

  @Test func test_check_withAChannelThatCannotBeCounted_saysSoAndStillCounts() async throws {
    await harness.prepare()
    try harness.world.deliver("one")
    harness.world.folder.write("box/ALPHA.seen", "nonsense\n")

    let result = await harness.run([
      "check", "--config", harness.config, "--client", "claude-code", "--folder",
      harness.world.project,
    ])

    #expect(result.status == 0 && result.out == "alice: 0 unhandled", "as stop counts: \(result)")
    #expect(result.err.contains("not counted: ") && result.err.contains("cursor"), "\(result.err)")
  }

  @Test func test_bind_theSameEntryAgain_isDone_andWritesOneEntry() async throws {
    await harness.prepare()

    let again = await harness.bind()

    #expect(again.status == 0 && again.out.contains("already"), "\(again)")
    #expect(try WakeConfigStore(path: harness.config).load()?.agents.count == 1, "one entry")
  }

  @Test func test_bind_anotherAgentToABoundFolder_isRefused() async {
    await harness.prepare()

    let other = await harness.bind(["--as", "alice", "--state-dir", "/other/state"])

    #expect(other.status == 1, "one entry per client and folder: \(other)")
  }

  @Test func test_unbind_namingTheAgent_removesOnlyAnEqualEntry() async throws {
    await harness.prepare()
    let unbind = [
      "unbind", "--config", harness.config, "--client", "claude-code", "--folder",
      harness.world.project,
    ]

    let other = await harness.run(unbind + ["--as", "bob", "--state-dir", harness.world.stateDir])

    #expect(other.status == 1, "another agent's entry is not ours: \(other)")
    #expect(try WakeConfigStore(path: harness.config).load()?.agents.count == 1, "it stays")
    let own = await harness.run(unbind + ["--as", "alice", "--state-dir", harness.world.stateDir])
    #expect(own.status == 0, "\(own.err)")
    #expect(try WakeConfigStore(path: harness.config).load()?.agents.isEmpty == true, "removed")
  }

  @Test(arguments: [["--state-dir", "/s"], ["--token-file", "/t"], ["--settings-dir", "/d"]])
  func test_unbind_withHalfAnAgent_removesNothing(extra: [String]) async throws {
    await harness.prepare()

    let result = await harness.run(
      [
        "unbind", "--config", harness.config, "--client", "claude-code", "--folder",
        harness.world.project,
      ] + extra)

    #expect(result.status == 1, "it names no whole agent: \(result)")
    #expect(try WakeConfigStore(path: harness.config).load()?.agents.count == 1, "it stays")
  }

  @Test(arguments: ["/", "HOME", "/nonexistent/folder"])
  func test_bind_ofAFolderThatIsTooWideOrMissing_isRefused(folder: String) async {
    let result = await harness.run([
      "bind", "--config", harness.config, "--client", "codex", "--folder",
      folder == "HOME" ? harness.world.home : folder, "--as", "alice",
    ])

    #expect(result.status == 1, "\(folder)")
  }

  @Test func test_bind_ofAnAgentThatDoesNotAnswer_isRefused() async throws {
    let result = await harness.bind(["--as", "nobody"])

    #expect(result.status == 1, "no settings script: \(result.err)")
    #expect(try WakeConfigStore(path: harness.config).load() == nil, "nothing written")
  }

  @Test func test_unbind_ofWhatIsNotBound_isRefused() async {
    let result = await harness.run([
      "unbind", "--config", harness.config, "--client", "codex", "--folder", harness.world.project,
    ])

    #expect(result.status == 1, "\(result)")
  }

  @Test func test_check_saysWhatStopWouldDo_andKeepsNoState() async throws {
    await harness.prepare()
    try harness.world.deliver("one")
    let check = [
      "check", "--config", harness.config, "--client", "claude-code", "--folder",
      harness.world.project,
    ]

    let result = await harness.run(check)

    #expect(result.status == 0 && result.out.contains("alice: 1 unhandled"), "\(result)")
    #expect(!harness.world.folder.exists("state/hook"), "no hook state")
    #expect(!(await harness.stop().out).isEmpty, "stop still blocks")
  }

  @Test func test_check_ofAnUnboundFolder_isStatusOne() async {
    let result = await harness.run([
      "check", "--config", harness.config, "--client", "codex", "--folder", harness.world.project,
    ])

    #expect(result.status == 1 && result.err.contains("not bound"), "\(result)")
  }

  @Test func test_version() async {
    #expect(await harness.run(["--version"]).out == AgentMailVersion.current, "the release only")
  }
}

/// Answers as commline does, at once, and keeps the limit each call was given.
private final class AnsweringCommline: ProcessRunner, @unchecked Sendable {
  private let lock = NSLock()
  private var calls: [(arguments: [String], limit: Duration)] = []

  func limits(of command: String) -> [Duration] {
    lock.withLock { calls.filter { $0.arguments.contains(command) }.map(\.limit) }
  }

  func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
    lock.withLock { calls.append((spec.arguments, timeout)) }
    let answer = spec.arguments.contains("whoami") ? #"{"name":"alice"}"# : #"{"entries":[]}"#
    return ProcessResult(
      status: 0, stdout: Data(answer.utf8), stderr: Data(), timedOut: false, truncated: false)
  }
}

/// The tight limits belong to a hook event: a person who typed the command waits for it.
struct HookPersonCommandTests {
  private let world: MailWorld

  init() throws {
    world = try MailWorld()
    // Longer than a hook event allows its settings script.
    try world.script("sleep 1.5\ncat '\(world.folder.file("alice.json"))'")
  }

  /// The limits of a hook event stay the tight ones of the program.
  private func run(
    _ command: String, _ extra: [String], personTimeout: Duration = .seconds(hangGuard)
  ) async -> (status: Int32, err: String) {
    let app = HookApp(
      home: world.home, programs: "/abs/bin", runner: ProcessGroupRunner(groups: ProcessGroups()),
      personTimeout: personTimeout)
    let result = await app.run(
      [command, "--config", world.folder.file("cfg/wake.json"), "--client", "claude-code"] + extra,
      environment: [:], input: { Data() }, commit: { true })
    return (result.status, result.complaints.joined(separator: "\n"))
  }

  @Test func test_bind_pastThePersonsLimit_refusesAndSaysWhy() async {
    let bound = await run(
      "bind", ["--folder", world.project, "--as", "alice", "--state-dir", world.stateDir],
      personTimeout: .milliseconds(100))

    #expect(bound.status == 1, "refused")
    #expect(bound.err.contains("the agent does not answer"), "why: \(bound.err)")
  }

  /// The second question of `bind` for an agent of commline, after its mail has been counted.
  @Test func test_bind_askingForTheNameOfTheToken_keepsToThePersonsLimit() async throws {
    let commline = world.folder.file("commline")
    try "#!/bin/sh\n".write(toFile: commline, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: commline)
    let runner = AnsweringCommline()
    let app = HookApp(
      home: world.home, programs: "/abs/bin", runner: runner, personTimeout: .seconds(77))

    let bound = await app.run(
      [
        "bind", "--config", world.folder.file("cfg/wake.json"), "--client", "claude-code",
        "--folder", world.project, "--name", "alice", "--store", world.folder.file("store"),
        "--token-file", world.folder.file("token"), "--commline", commline, "--state-dir",
        world.stateDir,
      ], environment: [:], input: { Data() }, commit: { true })

    #expect(bound.status == 0, "\(bound.complaints)")
    #expect(runner.limits(of: "whoami") == [.seconds(77)], "the person's limit, not the constant")
  }

  @Test func test_bindAndCheck_waitForASettingsScriptThatAHookEventWouldGiveUpOn() async {
    let bound = await run(
      "bind", ["--folder", world.project, "--as", "alice", "--state-dir", world.stateDir])
    #expect(bound.status == 0, "bind: \(bound.err)")

    let checked = await run("check", ["--folder", world.project])
    #expect(checked.status == 0, "check: \(checked.err)")
  }
}
