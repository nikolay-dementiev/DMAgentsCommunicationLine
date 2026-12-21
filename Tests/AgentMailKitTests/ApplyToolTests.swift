import AgentMailKit
import CryptoKit
import Foundation
import Testing

private func hex(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// A plan of `setup plan` with mail steps for the fixture: alice and bob of family `fam` are there.
private struct Plan {
  let world: ToolWorld
  var steps: [[String: Any]] = []
  var master: String { "\(world.settingsDir)/agents_settings.json" }
  var box: String { "\(world.root)/box/MAILBOX.md" }

  mutating func add(
    _ name: String, role: String, mailbox: String? = nil, create: Bool = false,
    extra: [String] = []
  ) {
    let path = mailbox ?? box
    var arguments = [
      "add-agent", name, "--family", "fam", "--mailbox", path, "--role", role, "--state-dir",
      "\(world.root)/state/\(name)", "--settings-dir", world.settingsDir,
    ]
    var writes = [
      ["path": master, "before": hex(world.masterBytes)],
      ["path": "\(world.settingsDir)/agents_settings_\(name).sh", "before": "absent"],
    ]
    if create {
      arguments.append("--create-mailbox")
      writes.append(["path": path, "before": "absent"])
    }
    steps.append(["program": "mail-settings", "arguments": arguments + extra, "writes": writes])
  }

  /// An agent on commline as setup plans it: what only the run learns is a placeholder.
  mutating func addCommline(_ name: String, principal: String? = nil) {
    world.folder.write("commline/bin/commline", "#!/bin/sh\n", mode: 0o700)
    let arguments = [
      "add-agent", name, "--family", "fam", "--principal", principal ?? "<principal:\(name)>",
      "--token-file", "<token:\(name)>", "--store", "\(world.root)/commline/store", "--state-dir",
      "\(world.root)/state/\(name)", "--settings-dir", world.settingsDir,
    ]
    let writes = [
      ["path": master, "before": hex(world.masterBytes)],
      ["path": "\(world.settingsDir)/agents_settings_\(name).sh", "before": "absent"],
    ]
    steps.append(["program": "mail-settings", "arguments": arguments, "writes": writes])
  }

  /// Writes the file and returns the command line that applies it.
  func command(sha: String? = nil) throws -> [String] {
    let data = try JSONSerialization.data(withJSONObject: ["version": 1, "steps": steps])
    let file = "\(world.root)/plan.json"
    try data.write(to: URL(fileURLWithPath: file))
    return ["apply", "--plan", file, "--plan-sha256", sha ?? hex(data)]
  }
}

/// Does something while the person is reading, then says yes.
private struct MeddlingTerminal: Terminal {
  let meddle: @Sendable () -> Void
  var isInteractive: Bool { true }
  func ask(_ question: String) -> String? {
    meddle()
    return "y"
  }
}

@Suite struct ApplyToolTests {
  private func yes() -> ScriptedTerminal { ScriptedTerminal(answers: ["y"]) }

  private func twoAgents(_ world: ToolWorld) -> Plan {
    var plan = Plan(world: world)
    plan.add("carol", role: "GAMMA")
    plan.add("dave", role: "DELTA", mailbox: "\(world.root)/new/demo.md", create: true)
    plan.add("erin", role: "EPSILON", mailbox: "\(world.root)/new/demo.md")
    return plan
  }

  @Test func oneQuestionAddsEveryAgentAndSaysWhoElseReads() async throws {
    let world = try ToolWorld()
    let terminal = yes()

    let result = await world.run(.settings, try twoAgents(world).command(), terminal: terminal)

    #expect(result.status == 0, "done: \(result.stderr)")
    #expect(try world.mode(of: "carol") == .file, "carol")
    #expect(try world.mode(of: "erin") == .file, "erin, on the mailbox dave brought")
    #expect(terminal.asked.count == 1, "one question: \(terminal.asked)")
    let screen = terminal.asked.first ?? ""
    #expect(screen.contains("also read by: alice, bob"), "who is there: \(screen)")
    #expect(screen.contains("also read by: erin"), "who comes with: \(screen)")
    #expect(screen.hasSuffix("Add them? [y/N] "), "the question")
  }

  @Test func nothingOutsideTheListedFilesAndTheSettingsFolderIsChanged() async throws {
    let world = try ToolWorld()
    let plan = twoAgents(world)
    let writes = plan.steps.flatMap { $0["writes"] as? [[String: String]] ?? [] }
    let listed = Set(writes.compactMap { $0["path"] })
    let command = try plan.command()
    let before = try files(under: world.root)

    let result = await world.run(.settings, command, terminal: yes())

    #expect(result.status == 0, "done: \(result.stderr)")
    let after = try files(under: world.root)
    let unlisted = Set(before.keys).union(after.keys).filter {
      before[$0] != after[$0] && !listed.contains($0) && !$0.hasPrefix(world.settingsDir + "/")
    }
    #expect(unlisted.isEmpty, "not in the plan: \(unlisted.sorted())")
    #expect(listed.allSatisfy { after[$0] != nil }, "every listed file is there")
  }

  private func files(under root: String) throws -> [String: Data] {
    var found: [String: Data] = [:]
    for name in try FileManager.default.subpathsOfDirectory(atPath: root) {
      let path = root + "/" + name
      var isFolder: ObjCBool = false
      FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
      if !isFolder.boolValue { found[path] = try Data(contentsOf: URL(fileURLWithPath: path)) }
    }
    return found
  }

  @Test func theQuestionNamesEveryFileAndStateFolder() async throws {
    let world = try ToolWorld()
    let terminal = ScriptedTerminal(answers: ["n"])

    _ = await world.run(.settings, try twoAgents(world).command(), terminal: terminal)

    let screen = terminal.asked.first ?? ""
    #expect(screen.contains("state folder \(world.root)/state/carol"), "where: \(screen)")
    #expect(screen.contains("agents_settings_carol.sh"), "the script: \(screen)")
  }

  @Test func aPathWithControlCharactersIsShownEscaped() async throws {
    let world = try ToolWorld()
    var command = try twoAgents(world).command()
    let odd = "\(world.root)/pl\u{1B}[2Jan.json"
    try FileManager.default.copyItem(atPath: command[2], toPath: odd)
    command[2] = odd
    let terminal = ScriptedTerminal(answers: ["n"])

    _ = await world.run(.settings, command, terminal: terminal)

    let screen = terminal.asked.first ?? ""
    #expect(!screen.isEmpty && !screen.contains("\u{1B}"), "no terminal control: \(screen)")
  }

  @Test func aChangeWhileTheQuestionStandsStopsTheRun() async throws {
    let world = try ToolWorld()
    let box = "\(world.root)/new/demo.md"
    let terminal = MeddlingTerminal { world.folder.write("new/demo.md", "someone's mail") }

    let result = await world.run(.settings, try twoAgents(world).command(), terminal: terminal)

    #expect(result.stderr.hasPrefix("file_changed"), "\(result.stderr)")
    #expect(try world.mode(of: "carol") == nil, "nothing added")
    #expect(FileManager.default.fileExists(atPath: box), "their file stays")
  }

  @Test func aFailureAfterTheMasterWasMadeIsNotCalledRefused() async throws {
    let world = try ToolWorld()
    try FileManager.default.removeItem(atPath: "\(world.settingsDir)/agents_settings.json")
    var plan = Plan(world: world)
    plan.steps = [
      [
        "program": "mail-settings", "arguments": ["init", "--settings-dir", world.settingsDir],
        "writes": [["path": plan.master, "before": "absent"]],
      ]
    ]
    plan.add("carol", role: "GAMMA", mailbox: "\(world.root)/none/MAILBOX.md")
    plan.steps[1]["writes"] = [
      ["path": plan.master, "before": "absent"],
      ["path": "\(world.settingsDir)/agents_settings_carol.sh", "before": "absent"],
    ]

    let result = await world.run(.settings, try plan.command(), terminal: yes())

    #expect(result.status == 1, "the master is there now: \(result.stderr)")
  }

  @Test func anAgentThatDiffersFromThePlanIsNotCalledUnchanged() async throws {
    let world = try ToolWorld()
    var plan = Plan(world: world)
    plan.add("carol", role: "GAMMA")
    let command = try plan.command()
    _ = await world.run(.settings, command, terminal: yes())
    let other = String(decoding: world.masterBytes, as: UTF8.self)
      .replacingOccurrences(of: "state\\/carol", with: "state\\/elsewhere")
      .replacingOccurrences(of: "state/carol", with: "state/elsewhere")
    try Data(other.utf8).write(to: URL(fileURLWithPath: plan.master))

    let result = await world.run(.settings, command, terminal: yes())

    #expect(result.status == 3, "not as planned: \(result.stdout)")
  }

  @Test func whatACutRunLeftBehindDoesNotStopTheNextOne() async throws {
    let world = try ToolWorld()
    let command = try twoAgents(world).command()
    world.folder.write(
      "settings/agents_settings_dave.sh", try ViewScript.text(agent: "dave"), mode: 0o700)
    world.folder.write("new/demo.md", "")

    let result = await world.run(.settings, command, terminal: yes())

    #expect(result.status == 0, "finished: \(result.stderr)")
    #expect(try world.mode(of: "dave") == .file, "dave")
  }

  @Test func aSecondRunChangesNothingAndAsksNothing() async throws {
    let world = try ToolWorld()
    let plan = twoAgents(world)
    let command = try plan.command()
    _ = await world.run(.settings, command, terminal: yes())
    let after = world.masterBytes
    let terminal = ScriptedTerminal()

    let result = await world.run(.settings, command + ["--json"], terminal: terminal)

    #expect(result.status == 0, "nothing to do: \(result.stderr)")
    #expect(result.stdout.contains(#""unchanged":["carol","dave","erin"]"#), "\(result.stdout)")
    #expect(terminal.asked.isEmpty, "no question")
    #expect(world.masterBytes == after, "nothing written")
  }

  @Test(arguments: [
    (ScriptedTerminal(answers: ["n"]), "declined"),
    (ScriptedTerminal(interactive: false, answers: ["y"]), "no_terminal"),
  ])
  func withoutAYesNothingIsChanged(terminal: ScriptedTerminal, code: String) async throws {
    let world = try ToolWorld()
    let before = world.masterBytes

    let result = await world.run(.settings, try twoAgents(world).command(), terminal: terminal)

    #expect(result.status == 3, "refused")
    #expect(result.stderr.hasPrefix(code), "\(result.stderr)")
    #expect(world.masterBytes == before, "unchanged")
    #expect(world.folder.read("new/demo.md") == nil, "no mailbox made")
  }

  @Test func anotherHashThanTheFilesIsRefused() async throws {
    let world = try ToolWorld()
    let terminal = yes()

    let result = await world.run(
      .settings, try twoAgents(world).command(sha: "00"), terminal: terminal)

    #expect(result.stderr.hasPrefix("plan_changed"), "\(result.stderr)")
    #expect(terminal.asked.isEmpty, "nothing shown")
  }

  @Test(arguments: [
    ["--observer-token-file", "/tmp/o"], ["--principal", "p1"], ["--binary", "/tmp/x"],
    ["--arrow", "=>"], ["--dry-run"], ["--settings-dir", "/tmp/elsewhere"],
  ])
  func anOptionSetupNeverWritesIsRefused(extra: [String]) async throws {
    let world = try ToolWorld()
    var plan = Plan(world: world)
    plan.add("carol", role: "GAMMA", extra: extra)

    let result = await world.run(.settings, try plan.command(), terminal: yes())

    #expect(result.status == 3, "refused: \(result.stdout)")
    #expect(result.stderr.hasPrefix("plan_invalid"), "\(result.stderr)")
  }

  @Test func anotherSubcommandOrAnUnlistedFileIsRefused() async throws {
    let world = try ToolWorld()
    var removing = Plan(world: world)
    removing.steps = [
      ["program": "mail-settings", "arguments": ["remove-agent", "alice"], "writes": [Any]()]
    ]
    var short = Plan(world: world)
    short.add("carol", role: "GAMMA")
    short.steps[0]["writes"] = [Any]()

    for plan in [removing, short] {
      let result = await world.run(.settings, try plan.command(), terminal: yes())

      #expect(result.stderr.hasPrefix("plan_invalid"), "\(result.stderr)")
    }
  }

  @Test func aFileThatIsNoLongerAsPlannedIsRefused() async throws {
    let world = try ToolWorld()
    let plan = twoAgents(world)
    let command = try plan.command()
    world.folder.write("new/demo.md", "someone's mail")
    let terminal = yes()

    let result = await world.run(.settings, command, terminal: terminal)

    #expect(result.stderr.hasPrefix("file_changed"), "\(result.stderr)")
    #expect(terminal.asked.isEmpty, "not asked")
  }

  @Test func aLaterAgentThatWouldBeRefusedStopsAllBeforeTheQuestion() async throws {
    let world = try ToolWorld()
    var plan = Plan(world: world)
    plan.add("carol", role: "GAMMA")
    plan.add("dave", role: "ALPHA")
    let before = world.masterBytes
    let terminal = yes()

    let result = await world.run(.settings, try plan.command(), terminal: terminal)

    #expect(result.stderr.hasPrefix("role_taken"), "\(result.stderr)")
    #expect(terminal.asked.isEmpty, "not asked")
    #expect(world.masterBytes == before, "carol is not added either")
  }
}

@Suite struct ApplyCommlineAgentTests {
  private func world() throws -> ToolWorld {
    let world = try ToolWorld()
    world.folder.write("commline/store/agents/p-carol.token", "secret", mode: 0o600)
    // The family has an observer token file, so commline is asked about the principal.
    world.directory.principals.append(
      PrincipalInfo(
        id: "p-carol", family: "fam", role: "agent", name: "carol", enabled: true, pending: 0,
        listeningSinceMs: nil))
    return world
  }

  @Test func aBoundAgentIsAddedWithItsPrincipalAndTokenFile() async throws {
    let world = try world()
    var plan = Plan(world: world)
    plan.addCommline("carol")
    let command = try plan.command() + ["--bind", "carol=p-carol"]
    let terminal = ScriptedTerminal(answers: ["y"])

    let result = await world.run(.settings, command, terminal: terminal)

    #expect(result.status == 0, "added: \(result.stderr)")
    let agent = try MasterFile.parse(world.masterBytes).agents["carol"]
    #expect(agent?.commline?.principalID == "p-carol", "the bound principal")
    #expect(
      agent?.commline?.tokenFile == "\(world.root)/commline/store/agents/p-carol.token",
      "its token file in the store")
    #expect(
      agent?.commline?.binary == "\(world.root)/commline/bin/commline", "the program of that store")
    let screen = terminal.asked.first ?? ""
    #expect(screen.contains("mails through commline as principal p-carol"), "\(screen)")
    #expect(screen.contains("\(world.root)/commline/bin/commline"), "the program: \(screen)")

    let made = world.masterBytes
    let again = ScriptedTerminal(answers: [])
    let second = await world.run(.settings, command, terminal: again)

    #expect(second.status == 0, "nothing left to do: \(second.stderr)")
    #expect(again.asked.isEmpty, "not asked again")
    #expect(world.masterBytes == made, "unchanged")
  }

  @Test(arguments: [
    [], ["--bind", "carol=../../x"], ["--bind", "other=p-carol"],
    ["--bind", "carol=p-carol", "--bind", "other=p-other"],
  ])
  func anAgentWithoutAGoodBindingIsRefused(bind: [String]) async throws {
    let world = try world()
    var plan = Plan(world: world)
    plan.addCommline("carol")

    let result = await world.run(
      .settings, try plan.command() + bind, terminal: ScriptedTerminal(answers: ["y"]))

    #expect(result.stderr.hasPrefix("plan_invalid"), "\(result.stderr)")
  }

  @Test func aPrincipalWrittenIntoThePlanIsRefused() async throws {
    let world = try world()
    var plan = Plan(world: world)
    plan.addCommline("carol", principal: "pid-alice")

    let result = await world.run(
      .settings, try plan.command() + ["--bind", "carol=p-carol"],
      terminal: ScriptedTerminal(answers: ["y"]))

    #expect(result.stderr.hasPrefix("plan_invalid"), "\(result.stderr)")
  }
}
