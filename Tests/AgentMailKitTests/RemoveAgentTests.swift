import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

/// `mail-settings remove-agent` takes one agent out of the master, and not while mail waits for it.
@Suite struct RemoveAgentTests {
  /// The kit fixture plus the file agent `carol`, alone in family `solo` on its own mailbox.
  private func world() async throws -> ToolWorld {
    let world = try ToolWorld()
    let added = await world.run(
      .settings,
      [
        "add-agent", "carol", "--family", "solo", "--mailbox", "\(world.root)/one/M.md", "--role",
        "GAMMA", "--create-mailbox", "--state-dir", "\(world.root)/state/carol",
      ], terminal: ScriptedTerminal(answers: ["y"]))
    try #require(added.status == 0, "added: \(added.stderr)")
    return world
  }

  private let waiting = "## 2026-12-01 09:00 [DELTA -> GAMMA: INFO] hello\nbody\n"

  private func remove(
    _ world: ToolWorld, _ extra: [String] = [], answer: String = "y", name: String = "carol"
  ) async -> KitResult {
    await world.run(
      .settings, ["remove-agent", name] + extra,
      terminal: ScriptedTerminal(answers: [answer]))
  }

  private func agents(_ world: ToolWorld) throws -> [String] {
    try MasterFile.parse(world.masterBytes).agents.keys.sorted()
  }

  private func script(_ world: ToolWorld) -> String {
    "\(world.settingsDir)/agents_settings_carol.sh"
  }

  private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

  @Test func theAgentAndItsScriptGoAndItsMailStays() async throws {
    let world = try await world()

    let result = await remove(world)

    #expect(result.status == 0, "removed: \(result.stderr)")
    #expect(try agents(world) == ["alice", "bob"], "only carol left the master")
    #expect(try MasterFile.parse(world.masterBytes).families["solo"] != nil, "the family stays")
    #expect(!exists(script(world)), "the generated script goes")
    #expect(exists("\(world.root)/one/M.md"), "the mailbox stays")
    #expect(result.stdout.contains("left \(world.root)/one/M.md"), "named: \(result.stdout)")
  }

  @Test func aScriptThatWasChangedByHandIsLeft() async throws {
    let world = try await world()
    try "# mine\n".write(toFile: script(world), atomically: true, encoding: .utf8)

    let result = await remove(world)

    #expect(result.status == 0, "removed: \(result.stderr)")
    #expect(exists(script(world)), "not ours to delete")
    #expect(result.stdout.contains("left \(script(world))"), "named: \(result.stdout)")
  }

  @Test func waitingMailKeepsTheAgent() async throws {
    let world = try await world()
    world.folder.write("one/M.md", waiting)
    let before = world.masterBytes

    let result = await remove(world, ["--json"])

    #expect(result.status == 3, "refused: \(result.stdout)")
    #expect(result.stdout.contains(#""code":"mail_waiting""#), "why: \(result.stdout)")
    #expect(result.stdout.contains(#""file":1"#), "how much: \(result.stdout)")
    #expect(world.masterBytes == before, "nothing changed")
  }

  @Test func mailThatCannotBeCountedKeepsTheAgent() async throws {
    let world = try await world()
    try FileManager.default.removeItem(atPath: "\(world.root)/one/M.md")

    let result = await remove(world)

    #expect(result.status == 3 && result.stderr.contains("mail_unknown"), "\(result.stderr)")
  }

  @Test(arguments: [("carol", true), ("y", false)])
  func abandoningMailAsksForTheNameOfTheAgent(_ answer: String, _ removed: Bool) async throws {
    let world = try await world()
    world.folder.write("one/M.md", waiting)

    let result = await remove(world, ["--abandon-mail"], answer: answer)

    #expect(result.status == (removed ? 0 : 3), "\(result.stderr)")
    #expect(try agents(world).contains("carol") != removed, "removed only when the name is typed")
    #expect(world.folder.read("one/M.md") == waiting, "no mail is touched")
  }

  @Test(arguments: [(false, "y", "no_terminal"), (true, "n", "declined")])
  func withoutConsentTheAgentStays(_ terminal: Bool, _ answer: String, _ code: String)
    async throws
  {
    let world = try await world()

    let result = await world.run(
      .settings, ["remove-agent", "carol"],
      terminal: ScriptedTerminal(interactive: terminal, answers: [answer]))

    #expect(result.status == 3 && result.stderr.contains(code), "\(result.stderr)")
    #expect(try agents(world).contains("carol"), "still there")
    #expect(exists(script(world)), "with its script")
  }

  @Test func aDryRunSaysWhatWouldGo() async throws {
    let world = try await world()
    let before = world.masterBytes

    let result = await remove(world, ["--dry-run", "--json"])

    #expect(result.stdout.contains(#""result":"would_remove""#), "\(result.stdout)")
    #expect(world.masterBytes == before && exists(script(world)), "nothing changed")
  }

  @Test(arguments: [("nobody", "unknown_agent"), ("bob", "listed_as_contact")])
  func anAgentThatCannotGoIsRefused(_ name: String, _ code: String) async throws {
    let world = try ToolWorld { value in
      var families = value["families"] as? [String: Any] ?? [:]
      families["other"] = [String: Any]()
      var agents = value["agents"] as? [String: Any] ?? [:]
      var ann = ContactsFixture.foreign("ann", from: agents)
      ann["contacts"] = ["bob"]
      agents["ann"] = ann
      value["families"] = families
      value["agents"] = agents
    }

    let result = await remove(world, name: name)

    #expect(result.status == 3 && result.stderr.contains(code), "\(result.stderr)")
  }

  @Test func mailThatArrivesWhileThePersonDecidesKeepsTheAgent() async throws {
    let world = try await world()
    let terminal = ArrivingMail {
      world.folder.write("one/M.md", waiting)
    }

    let result = await world.run(.settings, ["remove-agent", "carol"], terminal: terminal)

    #expect(result.status == 3 && result.stderr.contains("mail_waiting"), "\(result.stderr)")
    #expect(try agents(world).contains("carol"), "still there")
  }

  @Test func unacknowledgedCommlineMailKeepsTheAgent() async throws {
    let family = try await RealFamily()
    family.setModes("commline")
    try family.writeScripts()
    try await family.send(RealFamily.id1, route: .commline, file: false)

    let result = await KitMain.execute(
      tool: .settings,
      arguments: [
        "remove-agent", "bob", "--json", "--settings-dir", family.folder.file("settings"),
      ]
        + patientChannels, environment: [:])

    #expect(result.status == 3, "refused: \(result.stdout) \(result.stderr)")
    #expect(result.stdout.contains(#""commline":1"#), "one copy waits: \(result.stdout)")
    #expect(result.stdout.contains(#""code":"mail_waiting""#), "why: \(result.stdout)")
  }
}

/// A person who says yes, after mail has come in.
private struct ArrivingMail: Terminal {
  let arrive: @Sendable () -> Void
  var isInteractive: Bool { true }

  func ask(_ question: String) -> String? {
    arrive()
    return "y"
  }
}
