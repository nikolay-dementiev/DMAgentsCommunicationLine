import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation
import Testing

private final class Prompt: ConsentPrompt {
  let isInteractive: Bool
  var answer: String?
  var whileAsked: () throws -> Void = {}
  private(set) var failure: Error?
  private(set) var asked: [String] = []

  init(_ answer: String?, interactive: Bool = true) {
    self.answer = answer
    isInteractive = interactive
  }

  func ask(_ question: String) -> String? {
    asked.append(question)
    do { try whileAsked() } catch { failure = error }
    return answer
  }
}

/// Does what the two programs do to the files, so that a later run finds it.
private final class Runner: ApplyRunner {
  let fixture: SetupFixture
  var mailStatus: Int32 = 0
  /// The journal as it stood when each program was run.
  private(set) var journalAtCall: [String] = []
  private(set) var calls: [String] = []

  init(_ fixture: SetupFixture) { self.fixture = fixture }

  private var settings: URL { fixture.home.appendingPathComponent(".config/agent-mail") }

  private func journal() throws -> String {
    let folder = fixture.layout.supportFolder.appendingPathComponent("setup")
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    let name = try #require(names.first { $0.hasSuffix(".jsonl") }, "the journal")
    return try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
  }

  func installMail() throws {
    calls.append("install")
    journalAtCall.append(try journal())
    let layout = MailLayout(home: fixture.home)
    try fixture.write("installed", to: layout.manifestURL)
    try fixture.write("", to: layout.binFolder.appendingPathComponent("mail-settings"), mode: 0o700)
  }

  func installService() throws { calls.append("install-service") }

  func mailSettings(
    planFile: String, sha256: String, settingsFolder: String, bindings: [String]
  ) throws -> Int32 {
    calls.append("mail")
    journalAtCall.append(try journal())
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

  init(installed: Bool = false) throws {
    fixture = try SetupFixture()
    runner = Runner(fixture)
    if installed {
      let layout = MailLayout(home: fixture.home)
      try fixture.write("installed", to: layout.manifestURL)
      try fixture.write(
        "", to: layout.binFolder.appendingPathComponent("mail-settings"), mode: 0o700)
    }
    let folder = fixture.root.appendingPathComponent("boxes").path
    let extra = #","mailbox_folder":""# + folder + #"""#
    let data = Data(
      (#"{"version":1,"channel":"file","groups":[{"name":"demo","agents":["#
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

  func apply(_ prompt: Prompt, data: Data? = nil, otherHome: Bool = false) throws
    -> SetupApply.Outcome
  {
    let fixture = fixture
    return try SetupApply(
      home: fixture.home, otherHome: otherHome, prompt: prompt, runner: runner,
      connect: { _ in fatalError("a plan for files asks the service nothing") },
      ownerToken: { "" }, clean: { $0 },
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

  @Test func test_eachStep_isRecordedBeforeItsProgramRuns() throws {
    let world = try World()

    _ = try world.apply(Prompt("y"))

    let install = try #require(world.runner.journalAtCall.first, "install ran")
    #expect(install.contains(#""step-1""#), "step 1 was written first: \(install)")
    let mail = try #require(world.runner.journalAtCall.last, "the mail tool ran")
    #expect(mail.contains(#""step-4""#), "and every mail step: \(mail)")
  }

  @Test func test_aFileOfAFinishedStepThatChanged_stopsTheContinue() throws {
    let world = try World()
    world.runner.mailStatus = 3
    _ = world.code(Prompt("y"))
    try world.fixture.write("other", to: MailLayout(home: world.fixture.home).manifestURL)
    world.runner.mailStatus = 0
    let prompt = Prompt("y")

    #expect(world.code(prompt) == "plan_changed", "not the file the run left")
    #expect(prompt.asked.isEmpty && world.runner.calls.count == 2, "nothing shown or run")
  }

  @Test func test_oneMailStepMarkedDone_stillShowsEveryMailStep() throws {
    let world = try World()
    let plan = try SavedPlan(world.planData)
    do {
      let journal = try ApplyJournal.open(planSHA256: plan.sha256, home: world.fixture.home)
      for id in ["step-2", "step-3"] {
        try journal.start(id, writes: [])
        try journal.done(id, writes: [])
      }
    }
    let prompt = Prompt("n")

    #expect(world.code(prompt) == "declined", "it was asked")
    let screen = try #require(prompt.asked.first, "the screen")
    #expect(screen.contains("Create the mail settings."), "the tool may run it: \(screen)")
    #expect(screen.contains("agents_settings_writer.sh"), "and write this: \(screen)")
  }

  @Test func test_aRunThatCameInWhileTheQuestionStood_isRefused() throws {
    let world = try World()
    let plan = try SavedPlan(world.planData)
    let prompt = Prompt("y")
    let home = world.fixture.home
    prompt.whileAsked = {
      try ApplyJournal.open(planSHA256: plan.sha256, home: home).start("step-1", writes: [])
    }

    #expect(world.code(prompt) == "plan_changed", "another run started a step")
    #expect(prompt.failure == nil && world.runner.calls.isEmpty, "nothing run here")
  }

  @Test func test_anAgentThatAppearedAfterTheMailToolRefused_stopsTheContinue() throws {
    let world = try World()
    world.runner.mailStatus = 3
    _ = world.code(Prompt("y"))
    try world.fixture.write(
      #"{"version":1,"families":{"demo":{}},"agents":{"writer":{"family":"demo","mode":"file"}}}"#,
      to: world.fixture.home.appendingPathComponent(".config/agent-mail/agents_settings.json"))
    world.runner.mailStatus = 0

    #expect(world.code(Prompt("y")) == "plan_changed", "the refused run did not add that agent")
    #expect(world.runner.calls.count == 2, "nothing run")
  }

  @Test func test_aRefusalAfterAPartialRun_doesNotForgetWhatThatRunDid() throws {
    let world = try World()
    world.runner.mailStatus = 1
    _ = world.code(Prompt("y"))
    world.runner.mailStatus = 3
    _ = world.code(Prompt("y"))
    try world.fixture.write(
      #"{"version":1,"families":{"demo":{}},"agents":{"writer":{"family":"demo","mode":"file"}}}"#,
      to: world.fixture.home.appendingPathComponent(".config/agent-mail/agents_settings.json"))
    world.runner.mailStatus = 0

    #expect(try world.apply(Prompt("y")) == .applied, "the first run had added that agent")
  }

  @Test func test_whenEverythingItMadeIsGone_theSamePlanRunsAgain() throws {
    let world = try World()
    _ = try world.apply(Prompt("y"))
    for path in [".config", "Library/Application Support/agent-mail"] {
      try FileManager.default.removeItem(at: world.fixture.home.appendingPathComponent(path))
    }
    try FileManager.default.removeItem(at: world.fixture.root.appendingPathComponent("boxes"))
    let prompt = Prompt("y")

    #expect(try world.apply(prompt) == .applied, "asked and run again")
    #expect(prompt.asked.count == 1, "with a new yes")
    #expect(try world.apply(Prompt(nil)) == .alreadyApplied, "and recorded as done")
  }

  @Test func test_aDamagedRecord_isRefusedByItsPath() throws {
    let world = try World()
    let plan = try SavedPlan(world.planData)
    let record = world.fixture.layout.supportFolder.appendingPathComponent(
      "setup/\(plan.sha256).jsonl")
    try world.fixture.write("not a record\n", to: record)

    let refusal = #expect(throws: ApplyRefused.self) { try world.apply(Prompt("y")) }

    #expect(
      refusal?.reason.contains(record.path) == true,
      "says which file: \(String(describing: refusal))")
  }

  @Test func test_aMailToolThatDoesNotKnowApply_isSaidAndNothingIsLeftHalfRecorded() throws {
    let world = try World()
    world.runner.mailStatus = 3
    _ = world.code(Prompt("y"))
    world.runner.mailStatus = 2

    let stopped = #expect(throws: ApplyIncomplete.self) { try world.apply(Prompt("y")) }

    #expect(stopped?.reason.contains("commline install --mail-only") == true, "what to do")
    world.runner.mailStatus = 0
    #expect(try world.apply(Prompt("y")) == .applied, "and then it goes on")
  }

  @Test func test_aNoToTheOnlyMailSteps_isARefusalAndLaterRunsStillWork() throws {
    let world = try World(installed: true)
    world.runner.mailStatus = 3

    #expect(world.code(Prompt("y")) == "mail_refused", "nothing was changed")
    world.runner.mailStatus = 0
    #expect(try world.apply(Prompt("y")) == .applied, "and the plan can still be applied")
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

extension SetupApplyTests {
  @Test func test_ofAnotherHome_theInstallToRunNamesIt() throws {
    let world = try World()
    world.runner.mailStatus = 3
    _ = world.code(Prompt("y"))
    world.runner.mailStatus = 2

    let stopped = #expect(throws: ApplyIncomplete.self) {
      try world.apply(Prompt("y"), otherHome: true)
    }

    #expect(
      stopped?.reason.contains(
        "commline install --mail-only --home \(world.fixture.home.path), then") == true,
      "\(String(describing: stopped))")
  }
}
