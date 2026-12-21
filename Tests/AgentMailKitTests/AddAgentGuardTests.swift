import AgentMailApplication
import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

/// What keeps `add-agent` from handing one agent what belongs to another. The fixture holds alice
/// (ALPHA) and bob (BETA) of family `fam`.
@Suite struct AddAgentGuardTests {
  private func file(
    _ world: ToolWorld, name: String = "carol", family: String = "fam", role: String = "GAMMA",
    mailbox: String? = nil, state: String? = nil, extra: [String] = []
  ) -> [String] {
    [
      "add-agent", name, "--family", family, "--mailbox",
      mailbox ?? "\(world.root)/box/MAILBOX.md", "--role", role, "--state-dir",
      state ?? "\(world.root)/state/\(name)",
    ] + extra
  }

  private func commline(_ world: ToolWorld, token: String, binary: String = "/usr/bin/true")
    -> [String]
  {
    [
      "add-agent", "carol", "--family", "fam", "--principal", "pid-carol", "--token-file",
      "\(world.root)/\(token)", "--binary", binary, "--store", "\(world.root)/store",
      "--state-dir", "\(world.root)/state/carol",
    ]
  }

  private func world() throws -> ToolWorld {
    let world = try ToolWorld()
    world.folder.write("tokens/pid-carol.token", "secret", mode: 0o600)
    world.directory.principals.append(
      PrincipalInfo(
        id: "pid-carol", family: "fam", role: "agent", name: "carol", enabled: true, pending: 0,
        listeningSinceMs: nil))
    return world
  }

  private func run(_ world: ToolWorld, _ call: [String]) async -> KitResult {
    await world.run(.settings, call, terminal: ScriptedTerminal(answers: ["y"]))
  }

  private func refused(_ world: ToolWorld, _ call: [String], _ code: String) async {
    let before = world.masterBytes

    let result = await run(world, call)

    #expect(result.status == 3, "refused: \(result.stdout) \(result.stderr)")
    #expect(result.stderr.contains(code), "why: \(result.stderr)")
    #expect(world.masterBytes == before, "nothing changed")
  }

  private func script(_ world: ToolWorld, _ name: String) -> String? {
    world.folder.read("settings/agents_settings_\(name).sh")
  }

  @Test func aNameThatDiffersOnlyInCaseIsTaken() async throws {
    let world = try world()
    let before = script(world, "alice")

    await refused(world, file(world, name: "Alice"), "agent_exists")

    #expect(script(world, "alice") == before, "the script of alice is hers")
  }

  @Test(arguments: [("solo", "ALPHA"), ("fam", "alpha"), ("fam", "beta")])
  func aCursorOfAnotherAgentIsNotShared(_ family: String, _ role: String) async throws {
    let world = try world()
    world.folder.write("box/OTHER.md", "")
    let mailbox = family == "solo" ? "\(world.root)/box/OTHER.md" : nil

    await refused(
      world, file(world, family: family, role: role, mailbox: mailbox), "role_taken")
  }

  @Test func aRoleThatIsAPathIsRefused() async throws {
    let world = try world()

    await refused(world, file(world, role: "x/ALPHA"), "agent_invalid")
  }

  @Test(arguments: ["tokens/pid-bob.token", "observer.token"])
  func aTokenFileThatServesSomeoneElseIsRefused(_ token: String) async throws {
    let world = try world()

    await refused(world, commline(world, token: token), "token_file_taken")
  }

  @Test func theStateFolderOfAnotherAgentIsRefused() async throws {
    let world = try world()

    await refused(world, file(world, state: "\(world.root)/state/Bob"), "state_dir_taken")
  }

  @Test func aScriptSomeoneElseWroteIsNotReplaced() async throws {
    let world = try world()
    world.folder.write("settings/agents_settings_carol.sh", "# mine\n", mode: 0o700)

    await refused(world, file(world), "script_exists")

    #expect(script(world, "carol") == "# mine\n", "kept")
  }

  @Test func aScriptStaysWhenTheMasterHoldsItsAgent() async throws {
    let world = try world()
    let master = "\(world.settingsDir)/agents_settings.json"
    // Another tool adds to the master while this one reads its own change back.
    let dependencies = KitDependencies(
      clock: TickClock(), writer: AtomicMasterWriter(), terminal: ScriptedTerminal(answers: ["y"]),
      runner: MeddlingRunner(master: master), directory: world.directory)

    let result = await KitMain.execute(
      tool: .settings, arguments: file(world) + ["--settings-dir", world.settingsDir],
      environment: [:], dependencies: dependencies)

    #expect(result.status != 0, "the read back failed: \(result.stdout)")
    let holds = try MasterFile.parse(Data(contentsOf: URL(fileURLWithPath: master)))
      .agents["carol"]
    #expect(holds != nil, "the other writer kept carol")
    #expect(script(world, "carol") != nil, "so her script stays")
  }

  @Test func aMailboxMadeForAnAgentThatWasNotAddedIsTakenBack() async throws {
    let world = try world()
    let mailbox = "\(world.root)/new/MAILBOX.md"
    let dependencies = KitDependencies(
      clock: TickClock(), writer: AtomicMasterWriter(),
      terminal: ScriptedTerminal(answers: ["y"]), runner: FailingRunner(),
      directory: world.directory)

    let result = await KitMain.execute(
      tool: .settings,
      arguments: file(world, family: "solo", mailbox: mailbox, extra: ["--create-mailbox"])
        + ["--settings-dir", world.settingsDir], environment: [:], dependencies: dependencies)

    #expect(result.status != 0, "the read back failed: \(result.stdout)")
    #expect(!FileManager.default.fileExists(atPath: mailbox), "no empty mailbox stays")
  }

  @Test func anObserverTokenReachesAFamilyThatHadNone() async throws {
    let world = try world()
    let call = file(
      world, family: "solo", mailbox: "\(world.root)/one/M.md", extra: ["--create-mailbox"])
    _ = await run(world, call)
    let token = "\(world.root)/observer.token"

    let result = await run(world, call + ["--observer-token-file", token])
    let other = await run(world, call + ["--observer-token-file", "\(world.root)/else.token"])

    #expect(result.status == 0, "added: \(result.stderr)")
    #expect(
      try MasterFile.parse(world.masterBytes).families["solo"]?.observerTokenFile == token,
      "recorded")
    #expect(other.stderr.contains("observer_token_differs"), "another one: \(other.stderr)")
  }

  @Test func theQuestionNamesEveryValueThatIsRecorded() async throws {
    let world = try world()
    let terminal = ScriptedTerminal(answers: ["n"])

    _ = await world.run(
      .settings, commline(world, token: "tokens/pid-carol.token"), terminal: terminal)

    let question = terminal.asked.first ?? ""
    for value in ["pid-carol", "tokens/pid-carol.token", "/usr/bin/true", "\(world.root)/store"] {
      #expect(question.contains(value), "\(value): \(question)")
    }
  }

  @Test func theNamedProgramDoesNotRunBeforeTheAnswer() async throws {
    let world = try world()

    for terminal in [
      ScriptedTerminal(answers: ["n"]), ScriptedTerminal(interactive: false),
    ] {
      _ = await world.run(
        .settings, commline(world, token: "tokens/pid-carol.token"), terminal: terminal)
    }
    _ = await world.run(
      .settings, commline(world, token: "tokens/pid-carol.token") + ["--dry-run"],
      terminal: ScriptedTerminal())

    #expect(world.directory.calls == 0, "nothing was run")
  }

  @Test(arguments: ["fam\nwrite /x", "fam\u{1B}[2K"])
  func aValueWithControlCharactersIsUsage(_ family: String) async throws {
    let world = try world()

    let result = await run(world, file(world, family: family))

    #expect(result.status == 2, "usage: \(result.stderr)")
  }
}

/// Another writer changes the master while the script is read back, and the read back fails.
private struct MeddlingRunner: ProcessRunner {
  let master: String

  func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
    let data = try Data(contentsOf: URL(fileURLWithPath: master))
    var root = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    root["later"] = true
    try AtomicMasterWriter().replace(
      master: master, with: try JSONSerialization.data(withJSONObject: root))
    return ProcessResult(
      status: 1, stdout: Data(), stderr: Data("no".utf8), timedOut: false, truncated: false)
  }
}

private struct FailingRunner: ProcessRunner {
  func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
    ProcessResult(
      status: 1, stdout: Data(), stderr: Data("no".utf8), timedOut: false, truncated: false)
  }
}
