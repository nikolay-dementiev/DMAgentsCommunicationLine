import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// The report of a migration. Its JSON document is a contract that tooling outside this
/// repository reads by field name, so every field is read by name here.
struct FamilyMigrationReportTests {
  private let head = CreatedAgent(
    name: "example-head", role: "head", principalID: "p-head", tokenFile: "/s/agents/p-head.token",
    instructionFile: "/s/agents/p-head.md",
    commandFile: "/h/.claude/commands/commline-example-head.md")
  private let builder = CreatedAgent(
    name: "example-builder", role: "agent", principalID: "p-builder",
    tokenFile: "/s/agents/p-builder.token", instructionFile: "/s/agents/p-builder.md",
    commandFile: nil)

  private var report: FamilyMigrationReport {
    FamilyMigrationReport(
      family: "example", agents: [head, builder],
      counts: FamilyMigrationCounts(
        agentsPlanned: 2, agentsCreated: 2, agentsEnabled: 2, messagesSent: 2,
        messagesAcknowledged: 2, pendingAtEnd: 0))
  }

  /// The JSON text of the report, parsed again the way a reader of the document would.
  private func document() throws -> [String: Any] {
    let text = try WireCoding.encode(report.jsonValue)
    return try #require(
      JSONSerialization.jsonObject(with: text) as? [String: Any], "the document is an object")
  }

  @Test func test_theJSONDocument_hasEveryFieldOfVersionOne_readByName() throws {
    let document = try document()

    #expect(document["version"] as? Int == 1, "the version")
    #expect(document["family"] as? String == "example", "the family")
    let agents = try #require(document["agents"] as? [[String: Any]], "the agents")
    #expect(agents.count == 2, "both agents")
    #expect(agents[0]["name"] as? String == "example-head", "the name")
    #expect(agents[0]["role"] as? String == "head", "the role")
    #expect(agents[0]["principal_id"] as? String == "p-head", "the principal id")
    #expect(agents[0]["token_file"] as? String == "/s/agents/p-head.token", "the token file")
    #expect(agents[0]["instruction_file"] as? String == "/s/agents/p-head.md", "the instructions")
    #expect(
      agents[0]["command_file"] as? String == "/h/.claude/commands/commline-example-head.md",
      "the command file")
    #expect(agents[1]["command_file"] is NSNull, "no client: the command file is null, not absent")
    let counts = try #require(document["counts"] as? [String: Any], "the counts")
    #expect(counts["agents_planned"] as? Int == 2, "agents planned")
    #expect(counts["agents_created"] as? Int == 2, "agents created")
    #expect(counts["agents_enabled"] as? Int == 2, "agents enabled")
    #expect(counts["messages_sent"] as? Int == 2, "messages sent")
    #expect(counts["messages_acknowledged"] as? Int == 2, "messages acknowledged")
    #expect(counts["pending_at_end"] as? Int == 0, "pending at the end")
  }

  @Test func test_theTextReport_showsTheSameContent() {
    let text = report.textLines.joined(separator: "\n")

    for fragment in [
      "example", "example-head", "p-head", "/s/agents/p-head.token", "/s/agents/p-head.md",
      "/h/.claude/commands/commline-example-head.md", "example-builder", "p-builder",
      "/s/agents/p-builder.token",
    ] {
      #expect(text.contains(fragment), "the text mentions \(fragment)")
    }
    #expect(
      text.contains("planned 2") && text.contains("sent 2") && text.contains("pending at end 0"),
      "and ends with the counts: \(text)")
  }

  @Test func test_anAgentWithoutAClient_hasNoCommandLineInTheText() {
    let lines = report.textLines.filter { $0.contains("commline-example-builder") }

    #expect(lines.isEmpty, "no command file is named for the agent without a client")
  }

  @Test func test_anAgentWithoutARole_isNamedAloneInTheText_andNullInTheDocument() {
    let plain = CreatedAgent(
      name: "example-plain", role: nil, principalID: "p-plain", tokenFile: "/s/t",
      instructionFile: "/s/i", commandFile: nil)
    let report = FamilyMigrationReport(
      family: "example", agents: [plain],
      counts: FamilyMigrationCounts(
        agentsPlanned: 1, agentsCreated: 1, agentsEnabled: 1, messagesSent: 1,
        messagesAcknowledged: 1, pendingAtEnd: 0))

    #expect(report.textLines.contains("example-plain: principal p-plain"), "the name alone")
    guard case .object(let document) = report.jsonValue,
      case .array(let agents)? = document["agents"],
      case .object(let agent)? = agents.first
    else {
      Issue.record("the document lists the agent")
      return
    }
    #expect(agent["role"] == .null, "null in the document")
  }
}
