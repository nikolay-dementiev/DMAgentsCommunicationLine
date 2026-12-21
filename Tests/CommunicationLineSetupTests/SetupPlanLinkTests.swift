import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation
import Testing

struct SetupPlanLinkTests {
  private func answers(_ writer: String?, _ reader: String?) -> String {
    func agent(_ name: String, _ file: String?) -> String {
      #"{"name":"\#(name)","client":"claude-code","folder":"/tmp/p""#
        + (file.map { #","instruction_file":"\#($0)""# } ?? "") + "}"
    }
    return #"{"version":1,"channel":"file","mailbox_folder":"/tmp/boxes","groups":[{"name":"demo","#
      + #""agents":["# + agent("writer", writer) + "," + agent("reader", reader) + "]}]}"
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
        SetupAnswers.parse(data), data: data, existing: ExistingAccess(),
        planPath: "/tmp/plan.json")
  }

  @Test(arguments: [
    (0o620, "notes\n", "can be changed by others"),
    (0o600, "<!-- commline-mail:begin -->\n", "already holds a mail section"),
  ])
  func test_aFileThatLinkWillRefuse_isSaidByThePlan(mode: Int, text: String, why: String) throws {
    let fixture = try SetupFixture()
    let file = fixture.home.appendingPathComponent("work/CLAUDE.local.md")
    try fixture.write(text, to: file, mode: mode)

    let made = try plan(answers(file.path, nil), in: fixture)

    let note = try #require(made.notes.first { $0.hasPrefix("Instruction file of writer:") })
    #expect(note.contains(why), "the reason, before anything is applied")
    #expect(note.contains("before `setup apply`"), "and when to see to it")
    #expect(!note.contains("--links-only"), "there is no second plan")
    #expect(made.links.map(\.agent) == ["writer"], "the link stays in the plan")
  }

  @Test func test_applyDoesNotHoldAPlan_toTheNotesOnInstructionFiles() throws {
    let fixture = try SetupFixture()
    let file = fixture.home.appendingPathComponent("work/CLAUDE.local.md")
    try fixture.write("notes\n", to: file)
    let text = answers(file.path, nil)
    let saved = try SavedPlan(try WireCoding.encode(try plan(text, in: fixture).jsonValue))
    try FileManager.default.setAttributes([.posixPermissions: 0o620], ofItemAtPath: file.path)

    let again = try plan(text, in: fixture)

    #expect(again.notes.contains { $0.hasPrefix("Instruction file of") }, "the check sees it")
    #expect(saved.differences(from: again) == [], "apply does not touch the file")
  }

  @Test func test_thePlan_namesEachInstructionFile_andNotItsBytes() throws {
    let fixture = try SetupFixture()
    let there = fixture.home.appendingPathComponent("work/CLAUDE.local.md")
    let absent = fixture.home.appendingPathComponent("work/reader.md")
    try fixture.write("notes\n", to: there)

    let made = try plan(answers(there.path, absent.path), in: fixture)

    #expect(
      made.links.map(\.path) == [there, absent].map(\.standardizedFileURL.path),
      "one per agent that names a file")
    #expect(made.links.map(\.agent) == ["writer", "reader"], "and whose it is")
    guard case .object(let document) = made.jsonValue, case .array(let links)? = document["links"]
    else {
      Issue.record("the plan document lists its links")
      return
    }
    let keys: [[String]] = links.map { link in
      if case .object(let fields) = link { return fields.keys.sorted() }
      return []
    }
    #expect(
      keys == [["agent", "kind", "path"], ["agent", "kind", "path"]],
      "link reads the file when it shows it, so the plan holds no hash of it")
  }

  @Test func test_anAgentWithoutAnInstructionFile_hasNoLink() throws {
    let fixture = try SetupFixture()

    let made = try plan(answers(nil, nil), in: fixture)

    #expect(made.links.isEmpty, "nothing is added to any file")
  }

  @Test func test_twoAgentsOnOneInstructionFile_failTheCheck() throws {
    let fixture = try SetupFixture()
    let file = fixture.home.appendingPathComponent("work/CLAUDE.local.md").path

    let refused = #expect(throws: PlanRefused.self) {
      try plan(answers(file, file), in: fixture)
    }

    #expect(refused?.failures.map(\.code) == [.instructionFileShared], "one file, one section")
  }

  @Test func test_aPlanFileThatDoesNotHashToItsName_isStillNamed() throws {
    let fixture = try SetupFixture()
    let made = try plan(answers(nil, nil), in: fixture)
    guard case .object(var document) = made.jsonValue else {
      Issue.record("the plan is an object")
      return
    }
    document["plan_sha256"] = .string(String(repeating: "0", count: 64))

    let saved = try SavedPlan(try WireCoding.encode(WireValue.object(document)))

    #expect(saved.differences(from: made) == ["plan_sha256"], "it claims another name")
  }
}
