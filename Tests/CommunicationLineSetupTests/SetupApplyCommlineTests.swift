import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation
import Testing

/// The store of a service, in memory, as far as apply talks to it.
final class CommlineStore: ServiceConnection, @unchecked Sendable {
  struct Principal {
    let id: String
    let family: String
    let name: String
    var enabled = true
  }

  var principals: [Principal] = []
  var grants: [[String: WireValue]] = []
  var rules: [(String, String)] = []
  /// A service that was loaded and does not answer yet.
  var down = false
  /// The operation that is done and whose answer is then lost, once.
  var loses: String?
  private(set) var tokens: Set<String?> = []

  func exchange(_ request: WireRequest) throws -> WireResponse {
    tokens.insert(request.token)
    let result = answer(request)
    if loses == request.operation {
      loses = nil
      throw ServiceConnectionError.unreachable("the answer was lost")
    }
    return .success(result)
  }

  private func answer(_ request: WireRequest) -> WireValue {
    func text(_ key: String) -> String {
      if case .string(let value)? = request.arguments[key] { value } else { "" }
    }
    func list(_ key: String, _ items: [[String: WireValue]]) -> WireValue {
      .object([key: .array(items.map { .object($0) })])
    }
    switch request.operation {
    case "principal.create":
      let id = "p\(principals.count + 1)"
      principals.append(.init(id: id, family: text("family"), name: text("name")))
      return .object(["id": .string(id)])
    case "credential.issue":
      return .object(["token": .string("agent-credential-" + text("principal"))])
    case "whoami":
      let id = String((request.token ?? "").dropFirst("agent-credential-".count))
      guard let found = principals.first(where: { $0.id == id }) else { return .object([:]) }
      return .object([
        "principal_id": .string(found.id), "name": .string(found.name),
        "family": .string(found.family),
        "role": .null, "kind": .string("principal"),
      ])
    case "principal.disable":
      for index in principals.indices where principals[index].id == text("principal") {
        principals[index].enabled = false
      }
    case "principal.list":
      return list(
        "principals",
        principals.map {
          [
            "id": .string($0.id), "family": .string($0.family), "name": .string($0.name),
            "enabled": .bool($0.enabled),
          ]
        })
    case "grant.add":
      var grant = request.arguments
      grant["id"] = .integer(Int64(grants.count + 1))
      grants.append(grant)
    case "grant.revoke":
      for index in grants.indices where grants[index]["id"] == request.arguments["id"] {
        grants[index]["revoked"] = .bool(true)
      }
    case "grant.list": return list("grants", grants)
    case "rule.add": rules.append((text("from"), text("to")))
    case "rule.remove": rules.removeAll { $0 == (text("from"), text("to")) }
    case "rule.list":
      return list("rules", rules.map { ["from": .string($0.0), "to": .string($0.1)] })
    default: break
    }
    return .object([:])
  }

  /// What the planner is told the store holds.
  var existing: ExistingAccess {
    let names = Dictionary(
      uniqueKeysWithValues: principals.map { ($0.id, $0.family + "/" + $0.name) })
    func text(_ value: WireValue?) -> String {
      if case .string(let value)? = value { value } else { "" }
    }
    func named(_ kind: String, _ value: String) -> String {
      kind == "principal" ? names[value] ?? value : value
    }
    return ExistingAccess(
      grants: grants.map {
        let reader = text($0["reader_kind"])
        let target = text($0["target_kind"])
        return .init(
          readerKind: reader, reader: named(reader, text($0["reader"])), targetKind: target,
          target: named(target, text($0["target"])), targetFamily: "demo")
      },
      rules: rules.map { .init(from: $0.0, to: $0.1) },
      members: principals.filter(\.enabled).map { .init(family: $0.family, name: $0.name) })
  }
}

final class ApplyFakePrompt: ConsentPrompt {
  var isInteractive = true
  private(set) var asked: [String] = []
  var whileAsked: () -> Void = {}
  var answer: String? = "y"
  /// Answers for the next questions, before `answer` counts again.
  var answers: [String?] = []

  func ask(_ question: String) -> String? {
    asked.append(question)
    whileAsked()
    return answers.isEmpty ? answer : answers.removeFirst()
  }
}

/// Leaves the files that the two installs and the mail tool would leave.
final class ApplyFakeRunner: ApplyRunner {
  let fixture: SetupFixture
  private(set) var calls: [String] = []
  private(set) var bindings: [String] = []
  /// Run once, after the install has loaded the service.
  var breaksInstall: (() -> Void)?
  /// What the install of the service fails with, if it fails.
  var installError: (any Error)?

  init(_ fixture: SetupFixture) { self.fixture = fixture }

  func forget() { calls = [] }

  func installMail() throws { calls.append("install-mail") }

  func installService() throws {
    calls.append("install")
    try fixture.installCommline()
    try fixture.write("rows", to: fixture.layout.databaseURL)
    try fixture.write("plist", to: fixture.layout.plistURL)
    let layout = MailLayout(home: fixture.home)
    try fixture.write("installed", to: layout.manifestURL)
    try fixture.write("", to: layout.binFolder.appendingPathComponent("mail-settings"), mode: 0o700)
    fixture.loadOwnService()
    if let installError { throw installError }
    if let breaks = breaksInstall {
      breaksInstall = nil
      breaks()
      throw CocoaError(.fileWriteUnknown)
    }
  }

  func mailSettings(
    planFile: String, sha256: String, settingsFolder: String, bindings: [String]
  ) throws -> Int32 {
    calls.append("mail")
    self.bindings = bindings
    let settings = URL(fileURLWithPath: settingsFolder)
    try fixture.write(
      #"{"version":1,"families":{},"agents":{}}"#,
      to: settings.appendingPathComponent("agents_settings.json"))
    for name in ["writer", "reader"] {
      try fixture.write("s", to: settings.appendingPathComponent("agents_settings_\(name).sh"))
    }
    return 0
  }
}

struct CommlineWorld {
  let fixture: SetupFixture
  let runner: ApplyFakeRunner
  let store = CommlineStore()
  let planData: Data
  private(set) var token: String? = "owner-credential"

  /// With `running`, commline is installed and its service runs when the plan is made.
  /// With `linked`, both agents name an instruction file under `work/` in the home.
  /// With `onFile`, the agents use a mailbox file of their own instead of commline.
  init(
    running: Bool = false, linked: Bool = false, onFile: Bool = false, sends: Bool = false,
    hooks: Bool = false, client: String = "claude-code", homeName: String = "fixture-home"
  ) throws {
    fixture = try SetupFixture(homeName: homeName)
    runner = ApplyFakeRunner(fixture)
    if running {
      try runner.installService()
      runner.forget()
    }
    let home = fixture.home.path
    if linked {
      for name in ["writer", "reader"] {
        try FileManager.default.createDirectory(
          atPath: home + "/work/" + name, withIntermediateDirectories: true)
      }
    }
    if hooks {
      for name in ["writer", "reader"] {
        try FileManager.default.createDirectory(
          atPath: home + "/hooked/" + name, withIntermediateDirectories: true)
      }
    }
    let folder = { (name: String) in
      hooks ? #"\#(home)/hooked/\#(name)","hook":true"# : #"/tmp/p""#
    }
    let file = { (name: String) in
      linked ? #","instruction_file":""# + home + "/work/\(name)/CLAUDE.local.md\"" : ""
    }
    let data = Data(
      (#"{"version":1,"channel":"#
        + (onFile ? #""file","mailbox_folder":""# + home + #"/boxes""# : #""commline""#)
        + #","groups":[{"name":"demo","agents":["#
        + #"{"name":"writer","client":""# + client + #"","folder":""# + folder("writer")
        + file("writer")
        + "},"
        + #"{"name":"reader","client":""# + client + #"","folder":""# + folder("reader")
        + file("reader")
        + "}]}"
        + (sends
          ? #",{"name":"other","agents":[{"name":"helper","client":"codex","folder":"/tmp/r"}]}]"#
          : "]")
        + (onFile
          ? "}"
          : #","reads":[{"reader":"reader","agent":"writer"}]"#
            + (sends ? #","sends_across":[{"from_group":"demo","to_group":"other"}]}"# : "}")))
        .utf8)
    let plan = try SetupPlanner(home: fixture.home, discovery: Self.discover(fixture))
      .plan(
        SetupAnswers.parse(data), data: data, existing: ExistingAccess(), planPath: "/tmp/plan.json"
      )
    planData = try WireCoding.encode(plan.jsonValue)
  }

  static func discover(_ fixture: SetupFixture) -> DiscoveryReport {
    SetupDiscovery(
      home: fixture.home, userID: 501, launchd: fixture.launchd,
      system: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
      walkLimit: 10_000
    ).run(DiscoveryRequest(projects: [], mailboxes: []))
  }

  func apply(
    _ prompt: ApplyFakePrompt = ApplyFakePrompt(), withoutToken: Bool = false,
    otherHome: Bool = false
  ) throws -> SetupApply.Outcome {
    let fixture = fixture
    let store = store
    let token = withoutToken ? nil : token
    return try SetupApply(
      home: fixture.home, otherHome: otherHome, prompt: prompt, runner: runner,
      connect: { _ in store },
      ownerToken: {
        guard let token else { throw CocoaError(.fileNoSuchFile) }
        return token
      },
      clean: { $0 }, discover: { _ in Self.discover(fixture) },
      existing: {
        guard $0.commline.state == .running else { return ExistingAccess() }
        guard !store.down else { throw ServiceConnectionError.unreachable("not ready") }
        return store.existing
      }
    ).run(planData, path: "/tmp/plan.json")
  }

  var enabled: [String] { store.principals.filter(\.enabled).map(\.name) }

  var journal: String {
    let folder = fixture.layout.supportFolder.appendingPathComponent("setup")
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    return names.filter { $0.hasSuffix(".jsonl") }
      .compactMap { try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }
      .joined()
  }
}

struct SetupApplyCommlineTests {
  @Test func test_aPlanForCommline_makesAgentsRightsAndMailSettings() throws {
    let world = try CommlineWorld()
    let prompt = ApplyFakePrompt()

    #expect(try world.apply(prompt) == .applied, "done")
    #expect(world.runner.calls == ["install", "mail"], "one install, then the mail tool")
    #expect(world.enabled == ["writer", "reader"], "both agents")
    #expect(world.store.grants.count == 1, "one grant")
    #expect(world.store.grants.first?["reader"] == .string("p2"), "the reader")
    #expect(world.store.grants.first?["target"] == .string("p1"), "reads the writer")
    #expect(world.runner.bindings == ["writer=p1", "reader=p2"], "bound to what was made")
    #expect(world.store.tokens == ["owner-credential"], "as the owner")
    #expect(!world.journal.contains("owner-credential"), "the owner token is written nowhere")
    #expect(!world.journal.contains("agent-credential"), "nor an agent token")
    #expect(prompt.asked.count == 1, "one question of apply itself")
    #expect(try world.apply() == .alreadyApplied, "a second run does nothing")
    #expect(world.store.principals.count == 2, "nothing made twice")
  }

  @Test func test_theRecord_holdsWhatUndoNeeds() throws {
    let world = try CommlineWorld()

    _ = try world.apply()

    let folder = world.fixture.layout.supportFolder.appendingPathComponent("setup")
    let copy = try #require(
      try FileManager.default.contentsOfDirectory(atPath: folder.path).first {
        $0.hasSuffix(".plan.json")
      }, "the approved plan is kept beside the record")
    #expect(
      try Data(contentsOf: folder.appendingPathComponent(copy)) == world.planData, "byte for byte")
    #expect(world.journal.contains(#""added":true"#), "the grant was added by this run")
  }

  @Test(arguments: ["principal.create", "credential.issue", "grant.add"])
  func test_aLostAnswer_isContinuedWithoutADouble(operation: String) throws {
    let world = try CommlineWorld()
    world.store.loses = operation

    #expect(throws: ApplyIncomplete.self) { try world.apply() }
    #expect(try world.apply() == .applied, "the next run finishes")

    #expect(world.enabled.sorted() == ["reader", "writer"], "one enabled principal each")
    #expect(world.store.grants.count == 1, "the grant once")
    #expect(world.journal.contains(#""added":true"#), "and it is this run's")
    #expect(world.runner.calls.filter { $0 == "install" }.count == 1, "no second install")
  }

  @Test func test_aRunCutAfterTheCommandFile_removesOnlyItsOwn() throws {
    let world = try CommlineWorld()
    world.store.loses = "credential.issue"
    #expect(throws: ApplyIncomplete.self) { try world.apply() }
    let commands = world.fixture.layout.claudeCommandsFolder
    let command = commands.appendingPathComponent("commline-writer.md")
    try world.fixture.write("principal p1 writes here", to: command)

    #expect(try world.apply() == .applied, "the file named the principal of the cut run")
    #expect(try String(contentsOf: command, encoding: .utf8) != "principal p1 writes here", "new")
  }

  @Test func test_aCutRun_isNotContinuedBesideAServiceOfAnotherHome() throws {
    let world = try CommlineWorld()
    world.store.loses = "credential.issue"
    #expect(throws: ApplyIncomplete.self) { try world.apply() }
    world.fixture.launchd.job = LoadedJob(plistPath: "/tmp/other.plist", programPath: "/tmp/other")
    let calls = world.runner.calls
    let prompt = ApplyFakePrompt()

    let refused = #expect(throws: ApplyRefused.self) { try world.apply(prompt) }

    #expect(refused?.reason.contains("another home") == true, "\(String(describing: refused))")
    #expect(prompt.asked.isEmpty, "said before the question")
    #expect(world.runner.calls == calls, "and nothing is run")
  }

  @Test func test_withoutTheOwnerToken_aRunningServiceRefusesBeforeTheScreen() throws {
    let world = try CommlineWorld()
    world.store.loses = "grant.add"
    #expect(throws: ApplyIncomplete.self) { try world.apply() }
    let prompt = ApplyFakePrompt()

    let refusal = #expect(throws: ApplyRefused.self) {
      try world.apply(prompt, withoutToken: true)
    }

    #expect(refusal?.code == "no_owner_token", "says why")
    #expect(prompt.asked.isEmpty, "not asked")
  }

  @Test func test_rightsTheStoreAlreadyHolds_stopARunThatDidNotShowThem() throws {
    let world = try CommlineWorld()
    world.store.principals.append(.init(id: "old", family: "demo", name: "stranger"))

    let stopped = #expect(throws: ApplyIncomplete.self) { try world.apply() }

    #expect(stopped?.reason.contains("make a new plan") == true, "what to do")
    #expect(world.store.principals.count == 1, "no agent was added to that group")
  }

  @Test func test_whatAContinuedRunDisables_isOnTheScreen() throws {
    let world = try CommlineWorld()
    world.store.loses = "principal.create"
    #expect(throws: ApplyIncomplete.self) { try world.apply() }
    let prompt = ApplyFakePrompt()

    #expect(try world.apply(prompt) == .applied, "continued")

    let screen = prompt.asked.first ?? ""
    #expect(screen.contains("continues a run that stopped"), "\(screen)")
    #expect(screen.contains("Disable") && screen.contains("p1"), "names the principal: \(screen)")
    #expect(screen.contains("or made since"), "and does not claim to know who made it: \(screen)")
  }

  @Test func test_aPrincipalThatWasNotOnTheScreen_isNotDisabled() throws {
    let world = try CommlineWorld()
    world.store.loses = "principal.create"
    #expect(throws: ApplyIncomplete.self) { try world.apply() }
    let store = world.store
    let prompt = ApplyFakePrompt()
    prompt.whileAsked = {
      store.principals.append(.init(id: "byhand", family: "demo", name: "writer"))
    }

    #expect(throws: ApplyIncomplete.self) { try world.apply(prompt) }

    #expect(store.principals.first { $0.id == "byhand" }?.enabled == true, "left alone")
  }

  @Test func test_aRightGivenToAnAgentBetweenRuns_stopsTheContinue() throws {
    let world = try CommlineWorld()
    world.store.loses = "grant.add"
    #expect(throws: ApplyIncomplete.self) { try world.apply() }
    world.store.grants.append([
      "reader_kind": .string("principal"), "reader": .string("p1"),
      "target_kind": .string("global"),
    ])

    let refusal = #expect(throws: ApplyRefused.self) { try world.apply() }

    #expect(refusal?.code == "plan_changed", "not hidden: \(String(describing: refusal))")
  }

  @Test func test_aRecordedPrincipalThatIsNoLongerThatAgent_getsNoRight() throws {
    let world = try CommlineWorld()
    world.store.loses = "grant.add"
    #expect(throws: ApplyIncomplete.self) { try world.apply() }
    world.store.grants = []
    world.store.principals[0].enabled = false

    #expect(throws: (any Error).self) { try world.apply() }

    #expect(world.store.grants.isEmpty, "no right for a principal that is not the agent")
    #expect(!world.runner.calls.contains("mail"), "nor mail settings")
  }

  @Test func test_anInstallThatStoppedHalfWay_isRunAgain() throws {
    let world = try CommlineWorld()
    let store = world.store
    world.runner.breaksInstall = { store.down = true }
    #expect(throws: ApplyIncomplete.self) { try world.apply() }
    let prompt = ApplyFakePrompt()
    prompt.whileAsked = { store.down = false }

    #expect(try world.apply(prompt) == .applied, "the install repairs itself")
  }

  @Test func test_aRightAddedWhileTheQuestionIsOpen_stopsTheRunWithNothingChanged() throws {
    let world = try CommlineWorld(running: true)
    let store = world.store
    let prompt = ApplyFakePrompt()
    prompt.whileAsked = {
      store.grants.append([
        "reader_kind": .string("family"), "reader": .string("demo"),
        "target_kind": .string("global"),
      ])
    }

    let refusal = #expect(throws: ApplyRefused.self) { try world.apply(prompt) }

    #expect(refusal?.code == "plan_changed", "\(String(describing: refusal))")
    #expect(world.runner.calls.isEmpty, "nothing run")
    #expect(store.principals.isEmpty, "no agent made")
  }

  @Test func test_aRecordWithAnAgentBegunBeforeTheInstallWasDone_isRefused() throws {
    let world = try CommlineWorld()
    let store = world.store
    world.runner.breaksInstall = { store.down = true }
    #expect(throws: ApplyIncomplete.self) { try world.apply() }
    let folder = world.fixture.layout.supportFolder.appendingPathComponent("setup")
    let record = try #require(
      try FileManager.default.contentsOfDirectory(atPath: folder.path)
        .first { $0.hasSuffix(".jsonl") }, "the record")
    try ApplyJournal.open(planSHA256: String(record.dropLast(6)), home: world.fixture.home)
      .start("step-2", writes: [])

    let refusal = #expect(throws: ApplyRefused.self) { try world.apply() }

    #expect(refusal?.code == "record_unusable", "\(String(describing: refusal))")
    #expect(world.runner.calls == ["install"], "nothing more was run")
  }
}

extension SetupApplyCommlineTests {
  @Test func test_ofAnotherHome_theCommandAFailedInstallNamesNamesIt() throws {
    let world = try CommlineWorld()
    world.runner.installError = InstallError.ownerCredentialUnavailable

    let stopped = #expect(throws: ApplyIncomplete.self) { try world.apply(otherHome: true) }

    let command = "`commline owner recover --home \(world.fixture.home.path)`"
    #expect(stopped?.reason.contains(command) == true, "\(String(describing: stopped))")
  }
}
