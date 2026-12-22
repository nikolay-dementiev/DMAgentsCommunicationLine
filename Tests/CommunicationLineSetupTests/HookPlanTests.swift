import CommunicationLineSetup
import Foundation
import Testing

/// A plan lists the client file that gets the hook, and says early why `link` would refuse it.
struct HookPlanTests {
  private func plan(
    _ fixture: SetupFixture, agents: String
  ) throws -> SetupPlan {
    let answers =
      #"{"version":1,"channel":"commline","groups":[{"name":"demo","agents":["# + agents + "]}]}"
    let data = Data(answers.utf8)
    let report = SetupDiscovery(
      home: fixture.home, userID: 501, launchd: fixture.launchd,
      system: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
      walkLimit: 10_000
    ).run(DiscoveryRequest(projects: [], mailboxes: []))
    return try SetupPlanner(home: fixture.home, discovery: report)
      .plan(
        SetupAnswers.parse(data), data: data, existing: ExistingAccess(), planPath: "/tmp/plan.json"
      )
  }

  private func agent(_ name: String, _ client: String, folder: String, hook: Bool = true) -> String
  {
    #"{"name":"\#(name)","client":"\#(client)","folder":"\#(folder)","hook":\#(hook)}"#
  }

  private func hooks(_ plan: SetupPlan) -> [SetupPlan.Link] {
    plan.links.filter { $0.kind == .hook }
  }

  private func note(_ plan: SetupPlan) -> String {
    plan.notes.filter { $0.hasPrefix("Hook of ") }.joined(separator: "\n")
  }

  @Test func test_anAgentThatAsks_getsItsClientFileIntoThePlan() throws {
    let fixture = try SetupFixture()

    let plan = try plan(
      fixture,
      agents: agent("writer", "claude-code", folder: "/tmp/p") + ","
        + agent("reader", "codex", folder: "/tmp/q") + ","
        + agent("third", "copilot-cli", folder: "/tmp/r", hook: false))

    let home = fixture.home.path
    #expect(
      hooks(plan).map(\.path) == [home + "/.claude/settings.json", home + "/.codex/hooks.json"],
      "one file per asking agent")
    #expect(note(plan).isEmpty, "nothing stands in the way: \(plan.notes)")
  }

  @Test(arguments: ["gemini-cli", "qwen-code"])
  func test_aClientThatIsNotWritten_isSaidToBePrintOnly(client: String) throws {
    let fixture = try SetupFixture()

    let plan = try plan(fixture, agents: agent("writer", client, folder: "/tmp/p"))

    #expect(hooks(plan).isEmpty, "no file to write")
    #expect(note(plan).contains("writer"), "and said: \(plan.notes)")
  }

  @Test(arguments: [
    ("disabled", #"{"disableAllHooks":true}"#, "turned off"),
    (
      "other", #"{"hooks":{"Stop":[{"hooks":[{"command":"/x/agent-mail/bin/mail-hook"}]}]}}"#,
      "mail-hook"
    ),
    ("broken", "{", "JSON"),
  ])
  func test_aClientFileThatStandsInTheWay_isNamed(
    name: String, settings: String, says: String
  ) throws {
    let fixture = try SetupFixture()
    try fixture.write(settings, to: fixture.home.appendingPathComponent(".claude/settings.json"))

    let plan = try plan(fixture, agents: agent("writer", "claude-code", folder: "/tmp/p"))

    #expect(note(plan).contains(says), "\(name): \(plan.notes)")
  }

  @Test func test_theHomeFolderAndAFolderTwoAgentsShare_areSaid() throws {
    let fixture = try SetupFixture()

    let plan = try plan(
      fixture,
      agents: agent("writer", "claude-code", folder: fixture.home.path) + ","
        + agent("reader", "codex", folder: "/tmp/q") + ","
        + agent("third", "codex", folder: "/tmp/q"))

    #expect(note(plan).contains("too wide"), "\(plan.notes)")
    #expect(note(plan).contains("share"), "\(plan.notes)")
  }
}
