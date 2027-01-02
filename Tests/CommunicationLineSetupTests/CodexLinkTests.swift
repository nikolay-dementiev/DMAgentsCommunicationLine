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
}
