import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation
import Testing

private final class Prompt: ConsentPrompt {
  let isInteractive: Bool
  var answer: String?
  private(set) var asked: [String] = []

  init(_ answer: String?, interactive: Bool = true) {
    self.answer = answer
    isInteractive = interactive
  }

  func ask(_ question: String) -> String? {
    asked.append(question)
    return answer
  }
}

/// Does what the two programs do to the files, so that a later run finds it.
private final class Runner: ApplyRunner {
  let fixture: SetupFixture
  var mailStatus: Int32 = 0
  private(set) var calls: [String] = []

  init(_ fixture: SetupFixture) { self.fixture = fixture }

  private var settings: URL { fixture.home.appendingPathComponent(".config/agent-mail") }

  func installMail() throws {
    calls.append("install")
    let layout = MailLayout(home: fixture.home)
    try fixture.write("installed", to: layout.manifestURL)
    try fixture.write("", to: layout.binFolder.appendingPathComponent("mail-settings"), mode: 0o700)
  }

  func mailSettings(planFile: String, sha256: String, settingsFolder: String) throws -> Int32 {
    calls.append("mail")
    guard mailStatus == 0 else { return mailStatus }
    let boxes = fixture.root.appendingPathComponent("boxes/demo.md")
    try fixture.write("", to: boxes)
    let entries = ["writer", "reader"].map { name in
      #"""# + name + #"":{"family":"demo","mode":"file","file":{"mailbox":""# + boxes.path
        + #"","role":""# + name + #""}}"#
    }
    try fixture.write(
      #"{"version":1,"families":{"demo":{}},"agents":{"# + entries.joined(separator: ",") + "}}",
      to: settings.appendingPathComponent("agents_settings.json"))
    for name in ["writer", "reader"] {
      try fixture.write("s", to: settings.appendingPathComponent("agents_settings_\(name).sh"))
    }
    return 0
  }
}

private struct World {
  let fixture: SetupFixture
  let runner: Runner
  let planData: Data

  init(channel: String = "file") throws {
    fixture = try SetupFixture()
    runner = Runner(fixture)
    let folder = fixture.root.appendingPathComponent("boxes").path
    let extra = channel == "file" ? #","mailbox_folder":""# + folder + #"""# : ""
    let data = Data(
      (#"{"version":1,"channel":""# + channel + #"","groups":[{"name":"demo","agents":["#
        + #"{"name":"writer","client":"claude-code","folder":"/tmp/p"},"#
        + #"{"name":"reader","client":"claude-code","folder":"/tmp/p"}]}]"# + extra + "}").utf8)
    let plan = try SetupPlanner(home: fixture.home, discovery: Self.discover(fixture, []))
      .plan(
        SetupAnswers.parse(data), data: data, existing: ExistingAccess(), planPath: "/tmp/plan.json"
      )
    planData = try WireCoding.encode(plan.jsonValue)
  }

  static func discover(_ fixture: SetupFixture, _ mailboxes: [String]) -> DiscoveryReport {
    SetupDiscovery(
      home: fixture.home, userID: 501, launchd: fixture.launchd,
      system: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
      walkLimit: 10_000
    ).run(DiscoveryRequest(projects: [], mailboxes: mailboxes.map { URL(fileURLWithPath: $0) }))
  }

  func apply(_ prompt: Prompt, data: Data? = nil) throws -> SetupApply.Outcome {
    let fixture = fixture
    return try SetupApply(
      home: fixture.home, prompt: prompt, runner: runner, clean: { $0 },
      discover: { Self.discover(fixture, $0) }, existing: { _ in ExistingAccess() }
    ).run(data ?? planData, path: "/tmp/plan.json")
  }

  func code(_ prompt: Prompt, data: Data? = nil) -> String? {
    do {
      _ = try apply(prompt, data: data)
      return nil
    } catch let refusal as ApplyRefused {
      return refusal.code
    } catch is ApplyIncomplete {
      return "incomplete"
    } catch {
      return "\(error)"
    }
  }

  var journals: [String] {
    let folder = fixture.layout.supportFolder.appendingPathComponent("setup").path
    return (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
  }
}

struct SetupApplyTests {
  @Test func test_aYes_runsTheStepsOnce() throws {
    let world = try World()
    let prompt = Prompt("y")

    #expect(try world.apply(prompt) == .applied, "done")
    #expect(world.runner.calls == ["install", "mail"], "in the order of the plan")
    #expect(prompt.asked.count == 1, "one question here")

    let again = Prompt(nil)
    #expect(try world.apply(again) == .alreadyApplied, "the journal says so")
    #expect(again.asked.isEmpty && world.runner.calls.count == 2, "nothing again")
  }

  @Test func test_afterARunThatFinished_aRemovedFileIsSaidAndNothingRuns() throws {
    let world = try World()
    _ = try world.apply(Prompt("y"))
    try FileManager.default.removeItem(
      at: world.fixture.home.appendingPathComponent(".config/agent-mail/agents_settings.json"))

    #expect(world.code(Prompt("y")) == "plan_changed", "the journal alone is not believed")
    #expect(world.runner.calls.count == 2, "nothing run again")
  }

  @Test(arguments: [("n", true, "declined"), ("y", false, "no_terminal")])
  func test_withoutAYes_nothingRunsAndNothingIsWritten(
    answer: String, interactive: Bool, code: String
  ) throws {
    let prompt = Prompt(answer, interactive: interactive)
    let world = try World()

    #expect(world.code(prompt) == code, "refused")
    #expect(world.runner.calls.isEmpty, "no step")
    #expect(world.journals.isEmpty, "not even a journal")
  }

  @Test func test_anEditedPlan_isRefusedBeforeTheScreen() throws {
    let world = try World()
    let text = String(decoding: world.planData, as: UTF8.self)
    let edited = text.replacingOccurrences(of: #""access":[{"#, with: #""access":[],"x":[{"#)
    let prompt = Prompt("y")

    #expect(edited != text, "the edit was made")
    #expect(world.code(prompt, data: Data(edited.utf8)) == "plan_changed", "not what it would do")
    #expect(prompt.asked.isEmpty, "not shown")
  }

  @Test func test_aMachineThatChangedSinceThePlan_isRefused() throws {
    let world = try World()
    try world.fixture.write(
      #"{"version":1,"families":{},"agents":{}}"#,
      to: world.fixture.home.appendingPathComponent(".config/agent-mail/agents_settings.json"))

    #expect(world.code(Prompt("y")) == "plan_changed", "a master appeared")
  }

  @Test func test_stepsThisVersionDoesNotRun_areRefused() throws {
    let world = try World(channel: "commline")
    let prompt = Prompt("y")

    #expect(world.code(prompt) == "not_supported_yet", "agents on commline")
    #expect(prompt.asked.isEmpty && world.runner.calls.isEmpty, "nothing")
  }

  @Test func test_aRunThatStopped_isContinued() throws {
    let world = try World()
    world.runner.mailStatus = 3

    #expect(world.code(Prompt("y")) == "incomplete", "the programs are installed")
    world.runner.mailStatus = 0
    let prompt = Prompt("y")

    #expect(try world.apply(prompt) == .applied, "finished")
    #expect(prompt.asked.first?.contains("This continues") == true, "said so")
    #expect(world.runner.calls == ["install", "mail", "mail"], "no second install")
  }
}
