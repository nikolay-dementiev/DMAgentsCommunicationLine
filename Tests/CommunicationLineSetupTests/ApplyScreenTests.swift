import CommunicationLineSetup
import Foundation
import Testing

private func shown(_ answers: String, done: Set<String> = []) throws -> String {
  let fixture = try SetupFixture()
  let data = Data(answers.utf8)
  let report = SetupDiscovery(
    home: fixture.home, userID: 501, launchd: fixture.launchd,
    system: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
    walkLimit: 10_000
  ).run(DiscoveryRequest(projects: [], mailboxes: []))
  let plan = try SetupPlanner(home: fixture.home, discovery: report)
    .plan(
      SetupAnswers.parse(data), data: data, existing: ExistingAccess(), planPath: "/tmp/plan.json")
  return ApplyScreen(home: fixture.home, exists: { _ in false }, clean: { $0 })
    .text(plan, path: "/tmp/plan.json", done: done)
}

private func agents(_ channel: String, _ extra: String) -> String {
  #"{"version":1,"channel":""# + channel + #"","groups":[{"name":"demo","agents":["#
    + #"{"name":"writer","client":"claude-code","folder":"/tmp/p"},"#
    + #"{"name":"reader","client":"claude-code","folder":"/tmp/p"}]}]"# + extra + "}"
}

struct ApplyScreenTests {
  @Test func test_newAgentsWithOneRead_inPlainWords() throws {
    let text = try shown(
      agents("commline", #","reads":[{"reader":"reader","agent":"writer"}]"#))

    for line in [
      "Plan /tmp/plan.json (sha256 ", "Nothing has changed yet.",
      "  1. Install commline and start its service on this Mac.",
      #"  2. Create the agent "writer" in group "demo"."#,
      #"  4. Let "reader" read the mail of "writer"."#,
      "  6. Add the agents to the mail settings (asked once more).",
      #"  - Agents of group "demo" can send mail to each other."#,
      #"  - "reader" can read all mail of "writer"."#,
      "  new     ~/.claude/commands/commline-writer.md",
      "into ~/Library/Application Support/commline",
      "To stop now, answer n. Nothing will be changed.",
    ] {
      #expect(text.contains(line), "\(line) in:\n\(text)")
    }
    #expect(text.hasSuffix("Apply? [y/N] "), "the question")
    #expect(!text.contains("<principal:"), "no placeholders")
    #expect(!text.contains("Already true"), "nothing was there")
  }

  @Test func test_aSharedMailbox_namesWhoReads_andStepsAlreadyDoneAreNotListed() throws {
    let answers = agents("file", #","mailbox_folder":"/tmp/boxes""#)

    let text = try shown(answers, done: ["step-1", "step-2"])

    #expect(text.contains("This continues a run that stopped."), "\(text)")
    #expect(!text.contains("Install the mail programs"), "done already")
    #expect(!text.contains("Create the mail settings"), "done too")
    #expect(text.contains("  1. Add the agents to the mail settings"), "what is left")
    #expect(
      text.contains(#""reader" can read the mail of "writer" (one mailbox file)."#), "\(text)")
    #expect(try shown(answers).contains("  1. Install the mail programs on this Mac."), "fresh")
  }
}
