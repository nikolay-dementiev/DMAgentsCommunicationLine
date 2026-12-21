import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

/// `mail-settings add-agent` for an agent of the file mailbox. The fixture holds alice (ALPHA) and
/// bob (BETA) of family `fam` on one mailbox.
@Suite struct AddFileAgentTests {
  private func arguments(
    _ world: ToolWorld, name: String = "carol", family: String = "fam", role: String = "GAMMA",
    mailbox: String? = nil, extra: [String] = []
  ) -> [String] {
    [
      "add-agent", name, "--family", family, "--mailbox",
      mailbox ?? "\(world.root)/box/MAILBOX.md", "--role", role, "--state-dir",
      "\(world.root)/state/\(name)",
    ] + extra
  }

  private func document(_ world: ToolWorld) throws -> [String: Any] {
    try #require(
      try JSONSerialization.jsonObject(with: world.masterBytes) as? [String: Any], "the master")
  }

  private func yes() -> ScriptedTerminal { ScriptedTerminal(answers: ["y"]) }

  private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

  @Test func anAgentJoinsTheMailboxOfItsFamilyAndNothingElseChanges() async throws {
    let world = try ToolWorld { $0["mine"] = ["kept": true] }
    let before = try document(world)
    world.folder.write("box/MAILBOX.md", "## an entry\n")
    let terminal = yes()

    let result = await world.run(.settings, arguments(world), terminal: terminal)

    #expect(result.status == 0, "added: \(result.stderr)")
    let after = try document(world)
    var agents = try #require(after["agents"] as? [String: Any], "agents")
    let carol = try #require(agents.removeValue(forKey: "carol") as? [String: Any], "carol")
    #expect(carol["mode"] as? String == "file", "a file agent")
    let file = try #require(carol["file"] as? [String: String], "its channel")
    #expect(file["lock"] == "\(world.root)/box/append.lock", "the lock the others use")
    #expect(file["seen"] == "\(world.root)/box/GAMMA.seen", "its own cursor")
    #expect(
      NSDictionary(dictionary: agents).isEqual(before["agents"]), "the other agents are untouched")
    #expect(after["mine"] != nil, "an unknown field is kept")
    #expect(world.folder.read("box/MAILBOX.md") == "## an entry\n", "the mailbox is not written")
    #expect(!exists("\(world.root)/box/GAMMA.seen"), "no cursor is made")
    #expect(exists("\(world.settingsDir)/agents_settings_carol.sh"), "its view script")
    #expect(terminal.asked.count == 1, "asked once: \(terminal.asked)")
    #expect(result.stdout.contains("not changed"), "what was left: \(result.stdout)")
    #expect(result.stdout.contains("agent-mail --as carol status"), "next: \(result.stdout)")
  }

  @Test(arguments: [false, true])
  func aMissingMailboxIsCreatedOnlyWhenAsked(_ create: Bool) async throws {
    let world = try ToolWorld()
    let mailbox = "\(world.root)/new/MAILBOX.md"
    let call = arguments(
      world, family: "solo", mailbox: mailbox, extra: create ? ["--create-mailbox"] : [])

    let result = await world.run(.settings, call, terminal: yes())

    #expect(result.status == (create ? 0 : 3), "\(result.stdout) \(result.stderr)")
    #expect(exists(mailbox) == create, "created only when asked")
    #expect(create || result.stderr.contains("mailbox_missing"), "why: \(result.stderr)")
  }

  @Test(arguments: [
    ("solo", "GAMMA", "mailbox_of_another_family"), ("fam", "ALPHA", "role_taken"),
  ])
  func aMailboxOrRoleThatIsTakenIsRefused(_ family: String, _ role: String, _ code: String)
    async throws
  {
    let world = try ToolWorld()
    let before = world.masterBytes
    let terminal = yes()

    let result = await world.run(
      .settings, arguments(world, family: family, role: role), terminal: terminal)

    #expect(result.status == 3, "refused: \(result.stdout)")
    #expect(result.stderr.contains(code), "why: \(result.stderr)")
    #expect(world.masterBytes == before, "nothing changed")
    #expect(terminal.asked.isEmpty, "and nothing asked")
  }

  @Test(arguments: [(false, "y", "no_terminal"), (true, "n", "declined")])
  func withoutConsentNothingIsWritten(_ terminal: Bool, _ answer: String, _ code: String)
    async throws
  {
    let world = try ToolWorld()
    let before = world.masterBytes
    let mailbox = "\(world.root)/new/MAILBOX.md"

    let result = await world.run(
      .settings, arguments(world, family: "solo", mailbox: mailbox, extra: ["--create-mailbox"]),
      terminal: ScriptedTerminal(interactive: terminal, answers: [answer]))

    #expect(result.status == 3, "refused")
    #expect(result.stderr.contains(code), "why: \(result.stderr)")
    #expect(world.masterBytes == before, "the master")
    #expect(!exists(mailbox), "no mailbox")
    #expect(!exists("\(world.settingsDir)/agents_settings_carol.sh"), "no script")
  }

  @Test func aDryRunShowsTheChangeAndNeedsNoTerminal() async throws {
    let world = try ToolWorld()
    let before = world.masterBytes

    let result = await world.run(
      .settings, arguments(world, extra: ["--dry-run", "--json"]),
      terminal: ScriptedTerminal(interactive: false))

    #expect(result.status == 0, "done: \(result.stderr)")
    #expect(result.stdout.contains(#""result":"would_add""#), "\(result.stdout)")
    #expect(world.masterBytes == before, "nothing written")
    #expect(!exists("\(world.settingsDir)/agents_settings_carol.sh"), "no script")
  }

  @Test func theSameAgentAgainIsUnchangedAndADifferentOneUnderItsNameIsRefused() async throws {
    let world = try ToolWorld()
    _ = await world.run(.settings, arguments(world), terminal: yes())
    let before = world.masterBytes
    let terminal = ScriptedTerminal()

    let same = await world.run(.settings, arguments(world, extra: ["--json"]), terminal: terminal)
    let other = await world.run(.settings, arguments(world, role: "DELTA"), terminal: terminal)

    #expect(same.status == 0 && same.stdout.contains(#""result":"unchanged""#), "\(same.stdout)")
    #expect(other.status == 3 && other.stderr.contains("agent_exists"), "\(other.stderr)")
    #expect(world.masterBytes == before, "neither wrote")
    #expect(terminal.asked.isEmpty, "nor asked")
  }

  @Test func aNewFamilyRecordsTheObserverTokenAndSaysWhenThereIsNone() async throws {
    let world = try ToolWorld()
    let token = "\(world.root)/observer.token"

    let with = await world.run(
      .settings,
      arguments(
        world, family: "solo", mailbox: "\(world.root)/one/M.md",
        extra: ["--create-mailbox", "--observer-token-file", token]), terminal: yes())
    let without = await world.run(
      .settings,
      arguments(
        world, name: "dora", family: "duo", mailbox: "\(world.root)/two/M.md",
        extra: ["--create-mailbox"]), terminal: yes())

    #expect(with.status == 0 && without.status == 0, "\(with.stderr) \(without.stderr)")
    let file = try MasterFile.parse(world.masterBytes)
    #expect(file.families["solo"]?.observerTokenFile == token, "recorded")
    #expect(file.families["duo"]?.observerTokenFile == nil, "none made up")
    #expect(without.stdout.contains("cannot flip"), "said: \(without.stdout)")
    #expect(!with.stdout.contains("cannot flip"), "not said when there is one: \(with.stdout)")
  }

  @Test(arguments: [
    ["add-agent", "carol", "--family", "fam"],
    ["add-agent", "carol", "--mailbox", "/x", "--role", "R"],
    [
      "add-agent", "carol", "--family", "f", "--mailbox", "/x", "--role", "R", "--principal", "p",
      "--token-file", "/t",
    ],
  ])
  func anIncompleteOrDoubleChannelIsUsage(_ call: [String]) async throws {
    let world = try ToolWorld()

    let result = await world.run(.settings, call, terminal: yes())

    #expect(result.status == 2, "usage: \(result.stderr)")
  }

  @Test func onlyTheNamedAgentAndItsNewFamilyMayDiffer() throws {
    let before = Data(#"{"version":1,"families":{"f":{}},"agents":{"a":{"mode":"file"}}}"#.utf8)
    let added = Data(
      #"{"version":1,"families":{"f":{},"g":{}},"agents":{"a":{"mode":"file"},"b":{}}}"#.utf8)
    let touched = Data(
      #"{"version":1,"families":{"f":{},"g":{}},"agents":{"a":{"mode":"dual"},"b":{}}}"#.utf8)
    let family = Data(
      #"{"version":1,"families":{"f":{"retired":true},"g":{}},"agents":{"a":{"mode":"file"},"b":{}}}"#
        .utf8)

    #expect(MasterEdit.changesOnly(agent: "b", family: "g", from: before, to: added), "as named")
    #expect(!MasterEdit.changesOnly(agent: "b", family: "g", from: before, to: touched), "a")
    #expect(!MasterEdit.changesOnly(agent: "b", family: "g", from: before, to: family), "f")
  }
}
