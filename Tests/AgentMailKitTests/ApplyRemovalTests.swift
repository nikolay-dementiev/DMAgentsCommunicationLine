import AgentMailKit
import AgentMailTestSupport
import CryptoKit
import Foundation
import Testing

/// Says yes, and runs `between` once when the tool asks whether there is a terminal.
private final class ReplacingTerminal: Terminal, @unchecked Sendable {
  private let lock = NSLock()
  private var between: (() throws -> Void)?
  private var failed: String?
  var failure: String? { lock.withLock { failed } }

  init(_ between: @escaping () throws -> Void) { self.between = between }

  var isInteractive: Bool {
    lock.withLock {
      do {
        try between?()
      } catch {
        failed = "\(error)"
      }
      between = nil
      return true
    }
  }

  func ask(_ question: String) -> String? { "y" }
}

/// `mail-settings apply` with the remove steps of `commline setup undo`: an agent goes only when it
/// is still the one the run added, and never while mail waits for it.
@Suite struct ApplyRemovalTests {
  private let waiting = "## 2026-12-01 09:00 [DELTA -> GAMMA: INFO] hello\nbody\n"

  /// The fixture plus `carol` and `dave`, each alone in a family on its own mailbox.
  private func world() async throws -> ToolWorld {
    let world = try ToolWorld()
    for (name, family, role) in [("carol", "solo", "GAMMA"), ("dave", "duo", "DELTA")] {
      let added = await world.run(
        .settings,
        [
          "add-agent", name, "--family", family, "--mailbox", "\(world.root)/\(name)/M.md",
          "--role", role, "--create-mailbox", "--state-dir", "\(world.root)/state/\(name)",
        ], terminal: ScriptedTerminal(answers: ["y"]))
      try #require(added.status == 0, "added: \(added.stderr)")
    }
    return world
  }

  private func step(_ world: ToolWorld, _ name: String, family: String, role: String) -> [String:
    Any]
  {
    let master = "\(world.settingsDir)/agents_settings.json"
    return [
      "program": "mail-settings",
      "arguments": [
        "remove-agent", name, "--family", family, "--mailbox", "\(world.root)/\(name)/M.md",
        "--role", role, "--state-dir", "\(world.root)/state/\(name)", "--settings-dir",
        world.settingsDir,
      ],
      "writes": [
        ["path": master, "before": "absent"],
        ["path": "\(world.settingsDir)/agents_settings_\(name).sh", "before": "absent"],
      ],
    ]
  }

  private func command(_ world: ToolWorld, _ steps: [[String: Any]]) throws -> [String] {
    let data = try JSONSerialization.data(withJSONObject: ["version": 1, "steps": steps])
    let file = "\(world.root)/undo.json"
    try data.write(to: URL(fileURLWithPath: file))
    let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    return ["apply", "--plan", file, "--plan-sha256", sha, "--json"]
  }

  private func agents(_ world: ToolWorld) throws -> [String] {
    try MasterFile.parse(world.masterBytes).agents.keys.sorted()
  }

  private func document(_ result: KitResult) throws -> [String: Any] {
    try #require(
      try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
      "one object: \(result.stdout)\(result.stderr)")
  }

  @Test func oneQuestionRemovesEveryAgentOfTheRun() async throws {
    let world = try await world()
    let terminal = ScriptedTerminal(answers: ["y"])

    let result = await world.run(
      .settings,
      try command(
        world,
        [
          step(world, "carol", family: "solo", role: "GAMMA"),
          step(world, "dave", family: "duo", role: "DELTA"),
        ]), terminal: terminal)

    #expect(result.status == 0, "done: \(result.stderr)")
    #expect(try document(result)["removed"] as? [String] == ["carol", "dave"], "both")
    #expect(!(try agents(world)).contains("carol"), "carol is out")
    #expect(!(try agents(world)).contains("dave"), "dave is out")
    #expect(terminal.asked.count == 1, "one question: \(terminal.asked)")
    #expect(terminal.asked.first?.contains("carol") == true, "names them")
  }

  @Test func anAgentChangedSinceIsKept_andTheOthersGo() async throws {
    let world = try await world()

    let result = await world.run(
      .settings,
      try command(
        world,
        [
          step(world, "carol", family: "solo", role: "SOMEONE_ELSES"),
          step(world, "dave", family: "duo", role: "DELTA"),
        ]), terminal: ScriptedTerminal(answers: ["y"]))

    #expect(result.status == 0, "done: \(result.stderr)")
    #expect(try agents(world).contains("carol"), "not the agent this run added")
    #expect(try document(result)["removed"] as? [String] == ["dave"], "the other one")
    let kept = try document(result)["kept"] as? [[String: String]]
    #expect(kept == [["name": "carol", "code": "changed"]], "and said why")
  }

  @Test func anAgentReplacedWhileItsMailIsCountedIsKept() async throws {
    let world = try await world()
    let master = "\(world.settingsDir)/agents_settings.json"
    // Asked for after the counting and before the question: another entry takes carol's name.
    let terminal = ReplacingTerminal {
      let text = try String(contentsOfFile: master, encoding: .utf8)
      try Data(text.replacingOccurrences(of: "\"GAMMA\"", with: "\"OTHER\"").utf8)
        .write(to: URL(fileURLWithPath: master))
    }

    let result = await world.run(
      .settings,
      try command(
        world,
        [
          step(world, "carol", family: "solo", role: "GAMMA"),
          step(world, "dave", family: "duo", role: "DELTA"),
        ]), terminal: terminal)

    #expect(terminal.failure == nil, "the master was rewritten: \(terminal.failure ?? "")")
    #expect(result.status == 0, "done: \(result.stderr)")
    #expect(try agents(world).contains("carol"), "not the agent this run added")
    #expect(try document(result)["removed"] as? [String] == ["dave"], "the other one")
    #expect(
      try document(result)["kept"] as? [[String: String]]
        == [["name": "carol", "code": "changed"]], "and said why")
  }

  @Test func anAgentWithWaitingMailIsKept() async throws {
    let world = try await world()
    try Data(waiting.utf8).write(to: URL(fileURLWithPath: "\(world.root)/carol/M.md"))

    let result = await world.run(
      .settings, try command(world, [step(world, "carol", family: "solo", role: "GAMMA")]),
      terminal: ScriptedTerminal(answers: ["y"]))

    #expect(try agents(world).contains("carol"), "mail would have no reader")
    let kept = try document(result)["kept"] as? [[String: String]]
    #expect(kept == [["name": "carol", "code": "mail_waiting"]], "and said why")
  }

  @Test func anAgentThatIsGoneIsDone_andNothingIsAsked() async throws {
    let world = try await world()
    let terminal = ScriptedTerminal(answers: ["y"])

    let result = await world.run(
      .settings, try command(world, [step(world, "erin", family: "x", role: "R")]),
      terminal: terminal)

    #expect(result.status == 0, "done: \(result.stderr)")
    #expect(try document(result)["unchanged"] as? [String] == ["erin"], "already gone")
    #expect(terminal.asked.isEmpty, "nothing to decide")
  }

  @Test(arguments: ["n", ""])
  func anythingButYesRemovesNothing(answer: String) async throws {
    let world = try await world()
    let before = world.masterBytes

    let result = await world.run(
      .settings, try command(world, [step(world, "carol", family: "solo", role: "GAMMA")]),
      terminal: ScriptedTerminal(answers: [answer]))

    #expect(result.status == 3, "refused: nothing was changed")
    #expect(world.masterBytes == before, "not a byte of the master")
  }

  @Test func aPlanThatAddsAndRemovesIsRefused() async throws {
    let world = try await world()
    let add: [String: Any] = [
      "program": "mail-settings",
      "arguments": ["init", "--settings-dir", world.settingsDir],
      "writes": [["path": "\(world.settingsDir)/agents_settings.json", "before": "absent"]],
    ]
    let before = world.masterBytes

    let result = await world.run(
      .settings,
      try command(world, [add, step(world, "carol", family: "solo", role: "GAMMA")]),
      terminal: ScriptedTerminal(answers: ["y"]))

    #expect(result.status == 3, "setup writes no such plan")
    #expect(world.masterBytes == before, "nothing changed")
  }
}
