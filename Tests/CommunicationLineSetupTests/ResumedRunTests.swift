import CommunicationLineSetup
import CommunicationLineWire
import Foundation
import Testing

private func answersText(_ folder: String) -> String {
  #"{"version":1,"channel":"file","mailbox_folder":""# + folder
    + #"","groups":[{"name":"demo","agents":["#
    + #"{"name":"writer","client":"claude-code","folder":"/tmp/p"},"#
    + #"{"name":"reader","client":"claude-code","folder":"/tmp/p"}]}]}"#
}

/// A home where the approved plan was made and then run, in whole or in part, by hand.
private struct World {
  let fixture: SetupFixture
  let answers: Data
  let approved: SavedPlan
  var boxes: String { fixture.root.appendingPathComponent("boxes").path }
  var settings: URL { fixture.home.appendingPathComponent(".config/agent-mail") }

  init() throws {
    fixture = try SetupFixture()
    let folder = fixture.root.appendingPathComponent("boxes").path
    answers = Data(answersText(folder).utf8)
    try fixture.write(
      "installed",
      to: fixture.home.appendingPathComponent(
        "Library/Application Support/agent-mail/commline-mail-manifest.json"))
    let plan = try Self.plan(answers, fixture: fixture, before: nil)
    approved = try SavedPlan(try WireCoding.encode(plan.jsonValue))
  }

  static func plan(_ data: Data, fixture: SetupFixture, before: ResumedRun?) throws -> SetupPlan {
    let report = SetupDiscovery(
      home: fixture.home, userID: 501, launchd: fixture.launchd,
      system: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
      walkLimit: 10_000
    ).run(DiscoveryRequest(projects: [], mailboxes: []))
    let disk = DiskFileProbe()
    return try SetupPlanner(
      home: fixture.home, discovery: before?.asBefore(report) ?? report,
      files: before?.files(disk, home: URL(fileURLWithPath: "/fixture-home")) ?? disk
    ).plan(
      SetupAnswers.parse(data), data: data, existing: ExistingAccess(), planPath: "/tmp/plan.json")
  }

  /// What the first `count` steps of the plan leave behind.
  func run(_ count: Int, extra: String = "") throws -> ApplyJournal.State {
    var journal = ApplyJournal.State()
    var agents: [String] = []
    for step in approved.steps.prefix(count) {
      journal.started.insert(step.id)
      journal.done.insert(step.id)
      if step.arguments.first == "add-agent" {
        let name = step.arguments[1]
        agents.append(
          #"""# + name + #"":{"family":"demo","mode":"file","file":{"mailbox":""# + boxes
            + #"/demo.md","role":""# + name + #""}}"#)
        try fixture.write("", to: URL(fileURLWithPath: boxes + "/demo.md"))
        try fixture.write(
          "script", to: settings.appendingPathComponent("agents_settings_\(name).sh"))
      }
      let all = (agents + (extra.isEmpty ? [] : [extra])).joined(separator: ",")
      try fixture.write(
        #"{"version":1,"families":{"demo":{}},"agents":{"# + all + "}}",
        to: settings.appendingPathComponent("agents_settings.json"))
      for write in step.writes {
        journal.after[write.path] = try ResumedRun.hash(of: write.path, files: DiskFileProbe())
      }
    }
    return journal
  }

  func resumed(_ journal: ApplyJournal.State) -> ResumedRun {
    ResumedRun(saved: approved, journal: journal)
  }
}

struct ResumedRunTests {
  @Test func test_anUntouchedPlan_matchesItsOwnHash() throws {
    let world = try World()

    #expect(world.approved.isIntact, "as it was written")
    #expect(world.approved.steps.map(\.id) == ["step-1", "step-2", "step-3"], "its steps")
  }

  @Test(arguments: [1, 2, 3])
  func test_afterSomeSteps_thePlanIsMadeAgainAsItWas(count: Int) throws {
    let world = try World()
    let journal = try world.run(count)
    let resumed = world.resumed(journal)

    let again = try World.plan(world.answers, fixture: world.fixture, before: resumed)

    #expect(world.approved.differences(from: again, fileHashes: false) == [], "nothing else moved")
    #expect(resumed.changedFiles(DiskFileProbe()) == [], "files are as the steps left them")
  }

  @Test func test_withoutTheJournal_itsOwnWorkStopsIt() throws {
    let world = try World()
    _ = try world.run(2)

    #expect(throws: PlanRefused.self, "the agents are there now") {
      try World.plan(world.answers, fixture: world.fixture, before: nil)
    }
  }

  @Test func test_anotherReaderThatCameMeanwhile_isADifference() throws {
    let world = try World()
    let spy =
      #""spy":{"family":"demo","mode":"file","file":{"mailbox":""# + world.boxes
      + #"/demo.md","role":"spy"}}"#
    let journal = try world.run(2, extra: spy)

    let again = try World.plan(
      world.answers, fixture: world.fixture, before: world.resumed(journal))

    #expect(
      world.approved.differences(from: again, fileHashes: false).contains("access"),
      "spy reads the new agents")
  }

  @Test func test_aFileChangedSinceTheStep_isNamed() throws {
    let world = try World()
    let journal = try world.run(2)
    let script = world.settings.appendingPathComponent("agents_settings_writer.sh")
    let path = try #require(journal.after.keys.first { $0.hasSuffix("agents_settings_writer.sh") })
    try world.fixture.write("edited", to: script)

    #expect(world.resumed(journal).changedFiles(DiskFileProbe()) == [path], "by another hand")
  }
}
