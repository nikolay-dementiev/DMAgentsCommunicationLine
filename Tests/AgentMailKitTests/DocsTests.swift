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
