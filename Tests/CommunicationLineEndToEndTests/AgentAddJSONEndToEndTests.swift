import Foundation
import Testing

/// `commline agent add --json` through the built binary against the real service of a temporary
/// store. `install`, `uninstall` and `owner recover` are not run here: they act on launchd, and
/// are tested in process with a fake.
struct AgentAddJSONEndToEndTests {
  private func add(
    _ world: FamilyMigrateWorld, tokenFile: String, name: String = "alice"
  ) async throws -> (status: Int32, out: String, err: String) {
    try await world.installed.run(
      [
        "agent", "add", "--family", "ops", "--role", "agent", "--name", name, "--client",
        "claude-code", "--json", "--home", world.installed.home.url.path,
      ], tokenFile: tokenFile)
  }

  @Test func test_agentAdd_json_printsOneDocument_andNothingElse() async throws {
    let world = try await FamilyMigrateWorld.make()

    let result = try await add(world, tokenFile: world.layout.ownerTokenURL.path)

    #expect(result.status == 0, "the agent was added: \(result.err)")
    #expect(result.err.isEmpty, "nothing on standard error: \(result.err)")
    let document = try #require(
      try JSONSerialization.jsonObject(with: Data(result.out.utf8)) as? [String: Any],
      "standard output is one JSON object: \(result.out)")
    #expect(
      Set(document.keys) == [
        "version", "family", "principal_id", "name", "role", "token_file", "instruction_file",
        "command_file",
      ], "the fields of the page: \(document.keys.sorted())")
    #expect(document["version"] as? Int == 1, "version 1")
    #expect(document["family"] as? String == "ops", "the family")
    #expect(document["name"] as? String == "alice", "the name")
    let tokenFile = try #require(document["token_file"] as? String, "a token file")
    #expect(FileManager.default.fileExists(atPath: tokenFile), "the file the document names exists")
    let token = try String(contentsOfFile: tokenFile, encoding: .utf8)
      .trimmingCharacters(in: .newlines)
    #expect(!result.out.contains(token), "the token itself is never printed")
    #expect(
      try world.principals(family: "ops").count == 1, "the service lists the new principal")
  }

  @Test func test_agentAdd_json_aRefusalOfTheService_isOneDocumentWithItsCodeAndClassStatus()
    async throws
  {
    let world = try await FamilyMigrateWorld.make()
    let other = try await world.installed.addAgent(family: "ops", name: "someone")

    let result = try await add(world, tokenFile: other.tokenFile)

    #expect(result.status == 5, "a permission refusal is status 5: \(result.status)")
    #expect(result.out.isEmpty, "nothing on standard output: \(result.out)")
    let document = try #require(
      try JSONSerialization.jsonObject(with: Data(result.err.utf8)) as? [String: Any],
      "standard error is one JSON object: \(result.err)")
    let error = try #require(document["error"] as? [String: Any], "an error document")
    #expect(error["code"] as? String == "owner_required", "the wire code: \(error)")
    #expect(
      (error["message"] as? String)?.hasPrefix("agent add failed: ") == true,
      "the message is the sentence of the text mode: \(error)")
  }
}
