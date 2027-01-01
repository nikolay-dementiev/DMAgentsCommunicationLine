import AgentMailHook
import AgentMailShared
import AgentMailTestSupport
import Darwin
import Foundation
import Testing

private struct Outcome {
  let status: Int32
  let out: String
  let err: String
  let seconds: Double
}

/// The built `mail-hook`, run as a client runs it. Every folder it writes is given to `bind`, so
/// nothing of the real home is written.
private struct Program {
  let world: MailWorld

  var config: String { world.folder.file("cfg/wake.json") }

  func run(
    _ arguments: [String], input: String? = "", environment: [String: String] = [:],
    deaf: Bool = false, deafErrors: Bool = false
  ) async throws -> Outcome {
    let path = try #require(BuiltProducts.program("mail-hook"), "mail-hook is built")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.environment = environment
    let (stdin, out, err) = (Pipe(), Pipe(), Pipe())
    process.standardInput = stdin
    process.standardOutput = out
    process.standardError = err
    let started = ContinuousClock.now
    // A client that stopped listening: nobody is left to read what the program says.
    if deaf { try out.fileHandleForReading.close() }
    if deafErrors { try err.fileHandleForReading.close() }
    try process.run()
    if let input {
      try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
      try stdin.fileHandleForWriting.close()
    }
    let answer = deaf ? Pipe() : out
    if deaf { try answer.fileHandleForWriting.close() }
    let errors = deafErrors ? Pipe() : err
    if deafErrors { try errors.fileHandleForWriting.close() }
    let result = await OffPool.blocking { Blocking.collect(process, out: answer, err: errors) }
    let elapsed = started.duration(to: .now).components
    return Outcome(
      status: process.terminationStatus, out: String(decoding: result.out, as: UTF8.self),
      err: String(decoding: result.err, as: UTF8.self),
      seconds: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
  }

  var stopArguments: [String] { ["stop", "--client", "claude-code", "--config", config] }

  func input(session: String) -> String {
    """
    {"hook_event_name":"Stop","session_id":"\(session)","cwd":"\(world.project)",\
    "transcript_path":"/t","stop_hook_active":false}
    """
  }

  /// A `stop` of the bound session, run by the function the program calls.
  func stopInProcess(output: Int32) async -> Int32 {
    let payload = Data(input(session: "s1").utf8)
    return await HookProgram.run(
      stopArguments, home: world.home, programs: "/abs/bin",
      runner: ProcessGroupRunner(groups: ProcessGroups()),
      limits: .init(
        script: .seconds(hangGuard), channel: .seconds(hangGuard), presence: .seconds(hangGuard)),
      output: output, environment: [:], input: { payload }, commit: { true })
  }

  var bindArguments: [String] {
    [
      "bind", "--config", config, "--client", "claude-code", "--folder", world.project, "--as",
      "alice", "--settings-dir", world.settingsDir, "--state-dir", world.stateDir,
    ]
  }

  /// Preparation only, so the step runs here with a limit of the test: the built program allows a
  /// person's command 10 seconds, which an overloaded machine can use up.
  func bind() async throws {
    let bound = await HookApp(
      home: world.home, programs: "/abs/bin",
      runner: ProcessGroupRunner(groups: ProcessGroups()), personTimeout: .seconds(hangGuard)
    ).run(bindArguments, environment: [:], input: { Data() }, commit: { true })
    try #require(bound.status == 0, "bound: \(bound.complaints)")
  }
}

struct HookProgramTests {
  private let program: Program

  init() throws { program = Program(world: try MailWorld()) }

  /// A turn that is to be forced needs its answer inside the deadline of the hook, which load alone
  /// can use up. The steps of the program run here with limits of the test.
  @Test(.timeLimit(.minutes(10))) func test_boundAgentWithMail_isAskedForOneMoreTurn() async throws
  {
    try await program.bind()
    try program.world.deliver("one")
    let pipe = Pipe()
    let descriptor = pipe.fileHandleForWriting.fileDescriptor

    let first = await program.stopInProcess(output: descriptor)
    let second = await program.stopInProcess(output: descriptor)

    try pipe.fileHandleForWriting.close()
    let told = String(decoding: try pipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
    #expect(first == 0 && second == 0, "neither fails the turn: \(first) \(second)")
    #expect(told.hasSuffix("}\n"), "one answer: \(told)")
    #expect(told.contains("/agent-mail' --as 'alice'"), "beside the hook: \(told)")
    #expect(told.components(separatedBy: #""decision""#).count == 2, "once: \(told)")
  }

  /// Load may cut the program, and then its log says so; silence without a trace is a fault.
  @Test(.timeLimit(.minutes(10))) func test_theBuiltStop_answers_orSaysThatTimeCutIt() async throws
  {
    try await program.bind()
    try program.world.deliver("one")

    let result = try await program.run(program.stopArguments, input: program.input(session: "s1"))

    let log = program.world.folder.read("cfg/hook-events.jsonl") ?? ""
    let cuts = ["the deadline passed", "the answer ran out of time", "timed out"]
    #expect(result.status == 0, "\(result)")
    #expect(
      result.out.contains(#""decision":"block""#) || cuts.contains(where: log.contains),
      "answered, or cut and saying so: \(result) \(log)")
  }

  @Test(.timeLimit(.minutes(10))) func test_theBuiltProgram_binds() async throws {
    let bound = try await program.run(program.bindArguments)

    #expect(bound.status == 0, "the program answered: \(bound)")
    #expect(program.world.folder.read("cfg/wake.json")?.contains("alice") == true, "\(bound)")
  }

  /// The built program leads to the same steps, and takes no folder from its environment.
  @Test(.timeLimit(.minutes(10))) func test_theBuiltProgram_countsTheMail_underAHostileEnvironment()
    async throws
  {
    try await program.bind()
    try program.world.deliver("one")

    let result = try await program.run(
      [
        "check", "--config", program.config, "--client", "claude-code", "--folder",
        program.world.project,
      ],
      environment: [
        "HOME": "/nonexistent", "AGENT_MAIL_SETTINGS_DIR": "/nonexistent",
        "AGENT_MAIL_STATE_DIR": "/nonexistent",
      ])

    #expect(result.status == 0, "\(result)")
    #expect(result.out == "alice: 1 unhandled\n", "\(result)")
  }

  @Test(.timeLimit(.minutes(10))) func test_inputThatNeverEnds_isLeftAtTheDeadline() async throws {
    try FileManager.default.createDirectory(
      atPath: program.world.folder.file("cfg"), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let result = try await program.run(program.stopArguments, input: nil)

    #expect(result.status == 0 && result.out.isEmpty, "\(result)")
    let log = program.world.folder.read("cfg/hook-events.jsonl") ?? ""
    #expect(log.contains("deadline"), "and it leaves a trace: \(log)")
  }

  @Test(.timeLimit(.minutes(10)), arguments: ["session-start", "prompt", "session-end"])
  func test_anEventWhoseInputNeverEnds_isLeftAtTheDeadline(command: String) async throws {
    try FileManager.default.createDirectory(
      atPath: program.world.folder.file("cfg"), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])

    let result = try await program.run(
      [command, "--client", "claude-code", "--config", program.config], input: nil)

    #expect(result.status == 0 && result.out.isEmpty, "\(command): \(result)")
    let log = program.world.folder.read("cfg/hook-events.jsonl") ?? ""
    #expect(log.contains("deadline"), "\(command) leaves a trace: \(log)")
  }

  /// Whether a client is found above the program depends on who runs the tests, so that is left
  /// to the tests with a fixed tree. Here: the program, as built, says nothing and does not fail,
  /// whether it finished its work or was cut by its own deadline.
  @Test(.timeLimit(.minutes(10))) func test_anEventOfACommlineAgent_printsNothingAndExitsZero()
    async throws
  {
    let service = try await CommlineTestService.start()
    let alice = try await service.addAgent(family: "fam", name: "alice")
    try program.world.addCommline(service, as: alice)
    try await program.bind()
    let input = """
      {"hook_event_name":"SessionStart","session_id":"s1","cwd":"\(program.world.project)"}
      """

    let result = try await program.run(
      ["session-start", "--client", "claude-code", "--config", program.config], input: input)

    await service.stop()
    #expect(result.status == 0 && result.out.isEmpty && result.err.isEmpty, "\(result)")
  }

  @Test(.timeLimit(.minutes(10))) func test_anAnswerNobodyReads_isLogged() async throws {
    try await program.bind()
    try program.world.deliver("one")
    // It takes no byte, and no signal comes with the refusal as it would from a closed pipe.
    let unwritable = try FileHandle(forReadingFrom: URL(fileURLWithPath: "/dev/null"))

    let status = await program.stopInProcess(output: unwritable.fileDescriptor)

    #expect(status == 0, "the turn is not failed")
    let log = program.world.folder.read("cfg/hook-events.jsonl") ?? ""
    #expect(log.contains("could not be written"), "\(log)")
  }

  /// Nobody reads and the pipe is full: the answer can never be written.
  @Test(.timeLimit(.minutes(10))) func test_anAnswerThatCannotBeWritten_doesNotHoldTheTurn()
    async throws
  {
    try await program.bind()
    try program.world.deliver("one")
    let (stdin, out) = (Pipe(), Pipe())
    let descriptor = out.fileHandleForWriting.fileDescriptor
    let flags = fcntl(descriptor, F_GETFL)
    _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
    let filler = [UInt8](repeating: 0, count: 1024)
    while write(descriptor, filler, filler.count) > 0 {}
    while write(descriptor, filler, 1) > 0 {}
    _ = fcntl(descriptor, F_SETFL, flags)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: try #require(BuiltProducts.program("mail-hook")))
    process.arguments = program.stopArguments
    process.environment = [:]
    process.standardInput = stdin
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    try process.run()
    try stdin.fileHandleForWriting.write(contentsOf: Data(program.input(session: "s1").utf8))
    try stdin.fileHandleForWriting.close()

    _ = await eventually { !process.isRunning }

    let held = process.isRunning
    if held { kill(process.processIdentifier, SIGKILL) }
    #expect(!held && process.terminationStatus == 0, "ended by its own bound")
  }

  @Test(.timeLimit(.minutes(10))) func test_withNobodyListeningAtAll_stopStillExitsZero()
    async throws
  {
    try await program.bind()
    try program.world.deliver("one")
    // A folder where the log would be, so that the failure to log has to be said too.
    try FileManager.default.createDirectory(
      atPath: program.world.folder.file("cfg/hook-events.jsonl"), withIntermediateDirectories: false
    )

    let result = try await program.run(
      program.stopArguments, input: program.input(session: "s1"), deaf: true, deafErrors: true)

    #expect(result.status == 0, "\(result.status)")
  }

  @Test(.timeLimit(.minutes(10))) func test_aSlowSettingsScript_doesNotHoldTheTurn() async throws {
    try await program.bind()
    try program.world.script("sleep 3600 & sleep 3600")

    let result = try await program.run(program.stopArguments, input: program.input(session: "s1"))

    #expect(result.status == 0 && result.out.isEmpty, "\(result)")
    #expect(result.seconds < hangGuard, "not held by the script: \(result.seconds)")
  }

  /// The children are in groups of their own, so the signal that ends the program misses them.
  @Test(.timeLimit(.minutes(10))) func test_endedByASignal_takesItsChildrenWithIt() async throws {
    try await program.bind()
    let file = program.world.folder.file("child")
    try program.world.script("sleep 3600 & echo $! > '\(file)'; kill -TERM $PPID; wait")

    _ = try await program.run([
      "check", "--config", program.config, "--client", "claude-code", "--folder",
      program.world.project,
    ])

    let text = try #require(program.world.folder.read("child"), "the script ran")
    let child = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    defer { kill(child, SIGKILL) }
    let gone = await eventually { kill(child, 0) != 0 && errno == ESRCH }
    #expect(gone, "nothing is left running")
  }

  @Test func test_aWrongCommandLine_isStatusOne() async throws {
    let result = try await program.run(["stop"])

    #expect(result.status == 1 && result.out.isEmpty && !result.err.isEmpty, "\(result)")
  }
}
