import AgentMailKit
import Foundation
import Testing

/// `mail-settings contact add|remove <agent> <target>` writes the address book across
/// families in the master file, from a terminal, and the change is read back through the view script.
@Suite struct ContactToolTests {
  /// The kit fixture plus a second family `other` with the agent `ann`.
  private func world() throws -> ToolWorld {
    let world = try ToolWorld { value in
      var families = value["families"] as? [String: Any] ?? [:]
      families["other"] = ["quiet_window_s": 600]
      value["families"] = families
      var agents = value["agents"] as? [String: Any] ?? [:]
      agents["ann"] = ContactsFixture.foreign("ann", from: agents)
      value["agents"] = agents
    }
    let path = "\(world.settingsDir)/agents_settings_ann.sh"
    try ViewScript.text(agent: "ann").write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    return world
  }

  private func contacts(_ world: ToolWorld, _ agent: String = "alice") throws -> [String] {
    try MasterFile.parse(world.masterBytes).agents[agent]?.contacts ?? []
  }

  private func json(_ result: KitResult) throws -> [String: Any] {
    try #require(
      try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
      "stdout is JSON: \(result.stdout) \(result.stderr)")
  }

  @Test func addingAContactWritesItAndSaysThatAnAnswerNeedsTheOtherDirection() async throws {
    let world = try world()
    let result = await world.run(
      .settings, ["contact", "add", "alice", "ann"], terminal: ScriptedTerminal())
    #expect(result.status == 0, "done: \(result.stderr)")
    #expect(try contacts(world) == ["ann"], "the contact is in the master file")
    #expect(result.stdout.contains("alice: contact ann added"), "what was done: \(result.stdout)")
    #expect(
      result.stdout.contains("contact add ann alice"),
      "ann cannot answer until it lists alice too: \(result.stdout)")
    #expect(world.logLines().last?["to"] as? String == "ann", "logged with the new contacts")
  }

  @Test func theReminderIsLeftOutWhenTheOtherDirectionIsThere() async throws {
    let world = try world()
    _ = await world.run(
      .settings, ["contact", "add", "ann", "alice"], terminal: ScriptedTerminal())
    let text = await world.run(
      .settings, ["contact", "add", "alice", "ann"], terminal: ScriptedTerminal())
    #expect(text.status == 0, "done: \(text.stderr)")
    #expect(!text.stdout.contains("note:"), "no reminder: \(text.stdout)")
    _ = await world.run(
      .settings, ["contact", "remove", "alice", "ann"], terminal: ScriptedTerminal())
    let result = await world.run(
      .settings, ["contact", "add", "alice", "ann", "--json"], terminal: ScriptedTerminal())
    let document = try json(result)
    #expect(document["result"] as? String == "added", "the result")
    #expect(document["reciprocal"] as? Bool == true, "ann already lists alice")
  }

  @Test func removingAContactTakesItOutOfTheFile() async throws {
    let world = try world()
    _ = await world.run(
      .settings, ["contact", "add", "alice", "ann"], terminal: ScriptedTerminal())
    let result = await world.run(
      .settings, ["contact", "remove", "alice", "ann"], terminal: ScriptedTerminal())
    #expect(result.status == 0, "done: \(result.stderr)")
    #expect(try contacts(world) == [], "no contact is left")
    #expect(!result.stdout.contains("contact add"), "no reminder when a contact is removed")
  }

  @Test func theToolNeedsATerminal() async throws {
    let world = try world()
    let before = world.masterBytes
    let result = await world.run(
      .settings, ["contact", "add", "alice", "ann"], terminal: ScriptedTerminal(interactive: false))
    #expect(result.status == 3, "refused")
    #expect(world.masterBytes == before, "nothing changed")
  }

  @Test(arguments: [
    ["contact", "add", "alice", "bob"], ["contact", "add", "alice", "alice"],
    ["contact", "remove", "alice", "ann"],
  ])
  func aContactTheFileRefusesIsRefusedAndNothingChanges(arguments: [String]) async throws {
    let world = try world()
    let before = world.masterBytes
    let result = await world.run(.settings, arguments, terminal: ScriptedTerminal())
    #expect(result.status == 3, "\(arguments) is refused: \(result.stderr)")
    #expect(result.stderr.contains("contact_refused"), "named by its code: \(result.stderr)")
    #expect(world.masterBytes == before, "nothing changed")
  }

  @Test(arguments: [
    ["contact", "add", "ghost", "ann"], ["contact", "add", "alice", "ghost"],
    ["contact", "add", "alice"], ["contact", "borrow", "alice", "ann"],
  ])
  func anUnknownNameOrWordIsAUsageError(arguments: [String]) async throws {
    let world = try world()
    let result = await world.run(.settings, arguments, terminal: ScriptedTerminal())
    #expect(result.status == 2, "\(arguments) is a usage error: \(result.stderr)")
  }

  @Test func aViewScriptThatDoesNotShowTheContactRollsTheChangeBack() async throws {
    let world = try world()
    let script = "\(world.settingsDir)/agents_settings_alice.sh"
    try "#!/bin/bash\nexit 1\n".write(toFile: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script)
    let before = world.masterBytes
    let result = await world.run(
      .settings, ["contact", "add", "alice", "ann"], terminal: ScriptedTerminal())
    #expect(result.status == 1, "the read back failed: \(result.stderr)")
    #expect(world.masterBytes == before, "the master is as it was")
  }

  @Test func aViewScriptThatPrintsADocumentWithoutTheContactRollsTheChangeBack() async throws {
    let world = try world()
    let document = """
      {"version":1,"agent":"alice","family":"fam","mode":"commline","state_dir":"/x","file":null,
      "commline":{"binary":"/x/c","store":"/x/s","principal_id":"pid-alice","token_file":"/x/t"},
      "peers":[]}
      """
    let script = "\(world.settingsDir)/agents_settings_alice.sh"
    try "#!/bin/bash\ncat <<'EOF'\n\(document)\nEOF\n".write(
      toFile: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script)
    let before = world.masterBytes
    let result = await world.run(
      .settings, ["contact", "add", "alice", "ann"], terminal: ScriptedTerminal())
    #expect(result.status == 1, "the script does not show ann: \(result.stderr)")
    #expect(result.stderr.contains("readback_mismatch"), "named by its code: \(result.stderr)")
    #expect(world.masterBytes == before, "the master is as it was")
  }
}
