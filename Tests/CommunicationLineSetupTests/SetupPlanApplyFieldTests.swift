import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation
import Testing

private func answers(_ extra: String = "") -> String {
  #"{"version":1,"channel":"file","mailbox_folder":"/tmp/boxes","groups":[{"name":"demo","agents":["#
    + #"{"name":"writer","client":"claude-code","folder":"/tmp/p"},"#
    + #"{"name":"reader","client":"claude-code","folder":"/tmp/p"}]}]"# + extra + "}"
}

private func plan(_ text: String, in fixture: SetupFixture) throws -> SetupPlan {
  let data = Data(text.utf8)
  let report = SetupDiscovery(
    home: fixture.home, userID: 501, launchd: fixture.launchd,
    system: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
    walkLimit: 10_000
  ).run(DiscoveryRequest(projects: [], mailboxes: []))
  return try SetupPlanner(home: fixture.home, discovery: report)
    .plan(
      SetupAnswers.parse(data), data: data, existing: ExistingAccess(), planPath: "/tmp/plan.json")
}

struct SetupPlanApplyFieldTests {
  @Test func test_thePlan_carriesTheAnswersItWasMadeFrom() throws {
    let fixture = try SetupFixture()
    let text = answers("\n")

    let made = try plan(text, in: fixture)

    guard case .object(let document) = made.jsonValue else {
      Issue.record("the plan is an object")
      return
    }
    #expect(document["answers"] == .string(text), "byte for byte, so that it can be rebuilt")
    #expect(try plan(made.answers, in: fixture).sha256 == made.sha256, "rebuilt the same")
  }

  @Test func test_aMailStep_namesEveryFileAndFolderItMayTouch() throws {
    let fixture = try SetupFixture()
    let folder = fixture.home.standardizedFileURL.appendingPathComponent(".config/agent-mail").path

    let made = try plan(answers(), in: fixture)

    let add = try #require(made.steps.first { $0.arguments.contains("writer") })
    #expect(
      add.writes.map(\.path) == [
        folder + "/agents_settings.json", folder + "/agents_settings_writer.sh",
        "/tmp/boxes/demo.md",
      ], "the settings, the script of the agent and the new mailbox")
    #expect(add.createsIn == [folder, "/tmp/boxes"], "logs, history and the mailbox folder")
    let install = try #require(made.steps.first)
    #expect(
      install.createsIn == [
        MailLayout(home: fixture.home.standardizedFileURL).folder.path
      ], "where the programs go")
  }

  @Test func test_anAnswerNoStepActsOn_isNamedInTheNotes() throws {
    let fixture = try SetupFixture()

    let made = try plan(answers(#","round_trip":true"#), in: fixture)

    #expect(made.notes.contains { $0.contains("round_trip") }, "never believed done: \(made.notes)")
    #expect(
      try !plan(answers(), in: fixture).notes.contains { $0.contains("round_trip") },
      "not asked, not named")
  }

  @Test func test_theCommlineInstall_namesTheMailProgramsItPlacesToo() throws {
    let fixture = try SetupFixture()
    let text =
      #"{"version":1,"channel":"commline","groups":[{"name":"demo","agents":["#
      + #"{"name":"writer","client":"claude-code","folder":"/tmp/p"}]}]}"#
    let mail = MailLayout(home: fixture.home.standardizedFileURL)

    let made = try plan(text, in: fixture)

    let install = try #require(made.steps.first, "the install")
    #expect(install.writes.map(\.path).contains(mail.manifestURL.path), "the list of the programs")
    #expect(install.createsIn.contains(mail.folder.path), "programs and the notification app")
    #expect(made.notes.contains { $0.contains("by hand") }, "what it replaces: \(made.notes)")
  }
}
