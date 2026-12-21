import AgentMailDomain
import AgentMailKit
import Foundation
import Testing

/// docs/agent-mail/kit.md is a contract: its example parses with the real parser and the field tables list
/// exactly the fields the tools print.
@Suite struct KitDocsTests {
  private func document(file: String = #filePath) throws -> String {
    var url = URL(fileURLWithPath: file)
    for _ in 0..<3 { url.deleteLastPathComponent() }
    return try String(
      contentsOf: url.appendingPathComponent("docs/agent-mail/kit.md"), encoding: .utf8)
  }

  /// The names in the first column of the table that follows `heading`, up to the next heading.
  private func fields(after heading: String, in text: String) throws -> Set<String> {
    let lines = text.components(separatedBy: "\n")
    let start = try #require(lines.firstIndex(of: heading), "heading \(heading) exists")
    var names = Set<String>()
    var seenTable = false
    for line in lines[(start + 1)...] {
      if line.hasPrefix("#") { break }
      if line.hasPrefix("|") {
        seenTable = true
        let cell = line.split(separator: "|", omittingEmptySubsequences: false)[1]
          .trimmingCharacters(in: .whitespaces)
        if cell.hasPrefix("`") {
          names.insert(cell.trimmingCharacters(in: CharacterSet(charactersIn: "`")))
        }
      } else if seenTable {
        break
      }
    }
    return names
  }

  private func keys(_ result: KitResult) throws -> Set<String> {
    let object = try #require(
      try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
      "a document: \(result.stdout) \(result.stderr)")
    return Set(object.keys)
  }

  @Test func theMasterExampleParsesWithTheRealParser() throws {
    let text = try document()
    let start = try #require(text.range(of: "```json\n"), "an example exists")
    let end = try #require(text.range(of: "\n```", range: start.upperBound..<text.endIndex))
    let master = try MasterFile.parse(Data(text[start.upperBound..<end.lowerBound].utf8))
    #expect(master.agents.keys.sorted() == ["alice", "bob"], "both agents are read")
    #expect(master.agents["bob"]?.facade?.verifiedMs == 2000, "the marker is read")
    let homePrefix = "/" + "Users" + "/"
    #expect(!text.contains(homePrefix), "no private path in the docs")
  }

  @Test func theFlipTableListsEveryFieldOfTheDocument() async throws {
    let world = try ToolWorld()
    let result = await world.run(.flip, ["bob", "file", "--json"], terminal: ScriptedTerminal())
    #expect(try keys(result) == fields(after: "## mail-flip", in: document()), "flip fields")
  }

  @Test func theMarkFacadeTableListsEveryFieldOfTheDocument() async throws {
    let world = try ToolWorld()
    let result = await world.run(
      .settings, ["mark-facade", "alice", "--begin", "--json"], terminal: ScriptedTerminal())
    #expect(
      try keys(result) == fields(after: "## mail-settings mark-facade", in: document()),
      "mark-facade fields")
  }

  @Test func theInitTableListsEveryFieldOfTheDocument() async throws {
    let world = try ToolWorld()
    let result = await world.run(.settings, ["init", "--json"], terminal: ScriptedTerminal())
    #expect(
      try keys(result) == fields(after: "## mail-settings init", in: document()), "init fields")
  }

  /// Done, unchanged and refused runs print the same fields.
  @Test func theAddAgentTableListsEveryFieldOfEveryDocument() async throws {
    let world = try ToolWorld()
    let documented = try fields(after: "## mail-settings add-agent", in: document())
    let call = [
      "add-agent", "carol", "--family", "fam", "--mailbox", "\(world.root)/box/MAILBOX.md",
      "--role", "GAMMA", "--state-dir", "\(world.root)/state/carol", "--json",
    ]
    var taken = call
    taken[taken.firstIndex(of: "GAMMA") ?? 0] = "ALPHA"
    taken[1] = "dora"
    let added = await world.run(.settings, call, terminal: ScriptedTerminal(answers: ["y"]))
    let same = await world.run(.settings, call, terminal: ScriptedTerminal())
    let refused = await world.run(.settings, taken, terminal: ScriptedTerminal())
    #expect(try keys(added) == documented, "added")
    #expect(try keys(same) == documented, "unchanged")
    #expect(try keys(refused) == documented, "refused")
  }

  @Test func theRemoveAgentTableListsEveryFieldOfEveryDocument() async throws {
    let world = try ToolWorld()
    let documented = try fields(after: "## mail-settings remove-agent", in: document())
    let planned = await world.run(
      .settings, ["remove-agent", "bob", "--abandon-mail", "--dry-run", "--json"],
      terminal: ScriptedTerminal())
    let unknown = await world.run(
      .settings, ["remove-agent", "nobody", "--json"], terminal: ScriptedTerminal())
    #expect(try keys(planned) == documented, "would remove: \(planned.stdout)")
    #expect(try keys(unknown) == documented, "refused: \(unknown.stdout)")
  }

  @Test func theStatusTablesListEveryField() async throws {
    let world = try ToolWorld()
    let result = await world.run(.status, ["--json"], terminal: ScriptedTerminal())
    let text = try document()
    #expect(try keys(result) == fields(after: "## mail-status", in: text), "status fields")
    let object = try #require(
      try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any], "json")
    let row = try #require((object["agents"] as? [[String: Any]])?.first, "a row")
    #expect(
      Set(row.keys) == (try fields(after: "A row of `agents`:", in: text)),
      "agent row fields")
  }

  @Test func theRetireTableListsEveryFieldOfTheDocument() async throws {
    let world = try ToolWorld()
    let result = await world.run(
      .retire, ["fam", "--json"], terminal: ScriptedTerminal(interactive: false))
    #expect(try keys(result) == fields(after: "## mail-retire", in: document()), "retire fields")
  }

  @Test func theFlipsLogTableListsEveryFieldOfALine() async throws {
    let world = try ToolWorld()
    _ = await world.run(.flip, ["bob", "file"], terminal: ScriptedTerminal())
    let line = try #require(world.logLines().last, "a line was logged")
    #expect(
      Set(line.keys) == (try fields(after: "## flips.log", in: document())), "flips.log fields")
  }
}
