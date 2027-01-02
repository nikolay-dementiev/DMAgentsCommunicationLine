import CommunicationLineInstall
import CommunicationLineSetup
import Foundation
import Testing

/// A Codex agent on commline cannot reach the service from its sandbox: `setup link` makes a link
/// to `commline-agent` and offers the rule that lets exactly that run outside.
struct CodexLinkTests {
  private struct World {
    let hooked: Hooked
    var home: URL { hooked.world.fixture.home }
    var link: URL { HostLayout(home: home).agentEntryLink }
    var rules: URL { home.appendingPathComponent(".codex/rules") }

    init(client: String = "codex") throws {
      hooked = try Hooked(settingsHad: nil, client: client, linked: true)
    }

    func rule(_ principal: String) -> URL {
      rules.appendingPathComponent("commline-\(principal).rules")
    }

    func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    var instructions: String {
      text(home.appendingPathComponent("work/writer/CLAUDE.local.md")) ?? ""
    }
  }

  @Test func test_yesByDefault_writesOneRulePerAgentForExactlyItsCommand() throws {
    let world = try World()
    world.hooked.prompt.answers = ["y", ""]
    let store = HostLayout(home: world.home).storeFolder.path

    _ = try world.hooked.link()

    #expect(
      try FileManager.default.destinationOfSymbolicLink(atPath: world.link.path)
        == HostLayout(home: world.home).agentEntryBinary.path, "the link leads to the program")
    let rule = try #require(world.text(world.rule("p1")), "a rule for the first agent")
    let words = [world.link.path, "--store", store, "--token-file", store + "/agents/p1.token"]
    let pattern = "pattern = [" + words.map { "\"\($0)\"" }.joined(separator: ", ") + "]"
    #expect(rule.contains(pattern), "exactly these words: \(rule)")
    #expect(rule.contains("decision = \"allow\""), "and they are allowed")
    #expect(world.text(world.rule("p2")) != nil, "the second agent has its own")
    #expect(world.hooked.prompt.asked.count == 2, "one question of its own")
    #expect(world.hooked.prompt.asked.last?.contains("[Y/n]") == true, "yes is the default")
    #expect(world.hooked.prompt.asked.first?.contains(world.link.path) == true, "the link is shown")
    #expect(world.instructions.contains(world.link.path), "the section names the command")
    #expect(
      world.hooked.hook.calls.allSatisfy { $0.contains("--agent-entry") },
      "the wake text will name it")
  }

  @Test(arguments: ["n", nil] as [String?])
  func test_withoutAYes_noRuleIsWritten_andItIsAskedAgain(answer: String?) throws {
    let world = try World()
    world.hooked.prompt.answers = ["y", answer]

    _ = try world.hooked.link()

    #expect(world.text(world.rule("p1")) == nil, "no rule")
    #expect(!world.instructions.isEmpty, "the rest is done")

    world.hooked.prompt.answers = ["y"]
    _ = try world.hooked.link()

    #expect(world.text(world.rule("p1")) != nil, "a later run asks and writes it")
  }

  @Test func test_aRuleThePersonChanged_isNotOverwritten() throws {
    let world = try World()
    try world.hooked.world.fixture.write("# mine\n", to: world.rule("p1"))

    _ = try world.hooked.link()

    #expect(world.text(world.rule("p1")) == "# mine\n", "left as it is")
    #expect(world.text(world.rule("p2")) != nil, "the other is written")
  }

  @Test func test_anotherClient_getsNoLinkNoRuleAndNoQuestion() throws {
    let world = try World(client: "claude-code")

    _ = try world.hooked.link()

    #expect(world.hooked.prompt.asked.count == 1, "one question")
    #expect(!FileManager.default.fileExists(atPath: world.link.path), "no link")
    #expect(!FileManager.default.fileExists(atPath: world.rules.path), "no rules")
    #expect(!world.hooked.hook.calls.contains { $0.contains("--agent-entry") }, "no entry")
  }

  private func undo(_ world: World) throws -> SetupUndo.Outcome {
    let remover = Remover(world.hooked.world.fixture)
    remover.hook = world.hooked.hook
    let store = world.hooked.world.store
    return try SetupUndo(
      home: world.home, prompt: ApplyFakePrompt(), runner: remover, connect: { _ in store },
      ownerToken: { "owner-credential" }, clean: { $0 }
    ).run(world.hooked.world.planData, dryRun: false)
  }

  private func exists(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
  }

  @Test func test_undo_removesTheRulesAndTheLink() throws {
    let world = try World()
    _ = try world.hooked.link()

    let outcome = try undo(world)

    #expect(!exists(world.rule("p1")) && !exists(world.rule("p2")), "no rule left: \(outcome)")
    #expect(!exists(world.link), "and no link")
    #expect(outcome == .undone(kept: []), "nothing is kept: \(outcome)")
  }

  @Test func test_undo_keepsARuleThePersonChanged_andTheLinkItNames() throws {
    let world = try World()
    _ = try world.hooked.link()
    let changed = (world.text(world.rule("p1")) ?? "") + "# mine\n"
    try world.hooked.world.fixture.write(changed, to: world.rule("p1"))

    let outcome = try undo(world)

    #expect(world.text(world.rule("p1")) == changed, "kept as it is")
    #expect(!exists(world.rule("p2")), "the other goes")
    #expect(exists(world.link), "the link it names stays")
    guard case .undone(let kept) = outcome else {
      Issue.record("undone: \(outcome)")
      return
    }
    #expect(kept.contains { $0.contains("commline-p1.rules") }, "and it is said: \(kept)")
  }

  private func doctor(_ world: World) throws -> (check: DoctorCheck?, text: String) {
    let store = world.hooked.world.store
    let report = try Doctor(
      home: world.home, connect: { _ in store }, ownerToken: { "owner-credential" },
      programs: NoPrograms()
    ).run()
    return (
      report.checks.first { $0.id == "agent.codex" && $0.subject == "writer" },
      report.lines { $0 }.joined(separator: "\n")
    )
  }

  @Test func test_doctor_isContentWithTheRuleAndTheLinkAsMade() throws {
    let world = try World()
    _ = try world.hooked.link()

    #expect(try doctor(world).check?.state == .ok, "as made")
  }

  @Test(arguments: ["noRule", "noLink", "changed"])
  func test_doctor_saysThatCodexBlocksTheConnection(what: String) throws {
    let world = try World()
    _ = try world.hooked.link()
    switch what {
    case "noRule": try FileManager.default.removeItem(at: world.rule("p1"))
    case "noLink": try FileManager.default.removeItem(at: world.link)
    default: try world.hooked.world.fixture.write("# mine\n", to: world.rule("p1"))
    }

    let found = try doctor(world)

    #expect(found.check?.state == .problem, "\(what)")
    #expect(found.text.contains("Codex blocks the connection"), "\(found.text)")
    // A changed rules file is the person's: setup does not write over it.
    let mends = found.check?.fix.first?.contains("setup link --plan") == true
    #expect(mends == (what != "changed"), "\(String(describing: found.check))")
  }

  @Test func test_doctor_saysNothingOfCodex_forAnotherClient() throws {
    let world = try World(client: "claude-code")
    _ = try world.hooked.link()

    #expect(try doctor(world).check == nil, "no such check")
  }
}

private struct NoPrograms: DoctorPrograms {
  func output(of program: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
    (1, "")
  }
}
