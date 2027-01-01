import CommunicationLineCLI
import CommunicationLineDomain
import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineStart
import CommunicationLineWire
import Foundation
import Testing

/// The part of the service that switching uses.
private final class WakeService: @unchecked Sendable {
  private let lock = NSLock()
  private var rules: [(id: Int64, kind: String, source: String)] = []
  private var nextRule: Int64 = 0
  private var down = false
  private var disabled = false
  private var failing: Set<String> = []
  private var recorded: [String] = []

  var operations: [String] { lock.withLock { recorded } }
  var ruleSources: [String] { lock.withLock { rules.map { "\($0.kind):\($0.source)" } } }
  func allowByHand(_ kind: String, _ source: String) { lock.withLock { add(kind, source) } }
  func goDown() { lock.withLock { down = true } }
  func comeBack() { lock.withLock { down = false } }
  func fail(_ operation: String) { lock.withLock { _ = failing.insert(operation) } }
  func recover() { lock.withLock { failing = [] } }

  private func add(_ kind: String, _ source: String) {
    nextRule += 1
    rules.append((nextRule, kind, source))
  }

  func answer(_ request: WireRequest) throws -> WireResponse {
    try lock.withLock {
      recorded.append(request.operation)
      if down { throw ServiceConnectionError.unreachable("down") }
      if failing.contains(request.operation) {
        return .failure(code: .unknownToken, message: "\(request.operation) failed")
      }
      switch request.operation {
      case "whoami":
        if request.token == "stale" { return .failure(code: .unknownToken, message: "gone") }
        return .success(
          .object(
            request.token == "owner"
              ? ["kind": .string("owner")]
              : ["kind": .string("agent"), "principal_id": .string("id-1")]))
      case "principal.list":
        let reader: [String: WireValue] = [
          "id": .string("id-1"), "family": .string("team"), "name": .string("reader"),
          "enabled": .bool(!disabled),
        ]
        return .success(.object(["principals": .array([.object(reader)])]))
      case "setting.list":
        let values: [(String, Int64)] = [
          ("limits.starts.warm.principal", 11), ("limits.starts.warm.global", 22),
          ("limits.starts.cold.principal", 3), ("limits.starts.cold.global", 7),
          ("limits.starts.budget.week", 800), ("starts.price.warm", 5), ("starts.price.cold", 30),
          ("starts.warm_window", 3300),
        ]
        let entries = values.map {
          WireValue.object(["key": .string($0.0), "value": .integer($0.1)])
        }
        return .success(.object(["settings": .array(entries)]))
      case "start_rule.list":
        let rows = rules.map {
          WireValue.object([
            "id": .integer($0.id), "agent": .string("id-1"), "source_kind": .string($0.kind),
            "source": .string($0.source),
            "revoked_at_ms": .null,
          ])
        }
        return .success(.object(["rules": .array(rows)]))
      case "start_rule.add":
        if case .string(let family)? = request.arguments["source_family"] { add("family", family) }
        if case .string(let id)? = request.arguments["source_principal"] { add("principal", id) }
        return .success(.object(["id": .integer(nextRule)]))
      case "principal.disable":
        disabled = true
        return .success(.object([:]))
      case "start_rule.remove":
        if case .integer(let id)? = request.arguments["id"] { rules.removeAll { $0.id == id } }
        return .success(.object([:]))
      case "starter.issue":
        return .success(.object(["token": .string("starter-secret")]))
      default:
        return .success(.object([:]))
      }
    }
  }
}

private final class Asked: @unchecked Sendable {
  private let lock = NSLock()
  private var list: [String] = []
  var questions: [String] { lock.withLock { list } }
  func add(_ question: String) { lock.withLock { list.append(question) } }
}

/// A home where `team/reader` can be switched on.
private final class WakeWorld {
  let home = "/tmp/clw-" + UUID().uuidString.prefix(8).lowercased()
  let service = WakeService()
  let launchd = CountingLaunchd()
  var terminal = true
  var answer = "yes"
  private(set) var asked: [String] = []
  private(set) var output = ""
  private(set) var errors = ""

  var support: String { home + "/Library/Application Support/commline" }
  var store: URL { URL(fileURLWithPath: support + "/store", isDirectory: true) }
  var consents: ConsentStore { ConsentStore(storeFolder: store) }
  var token: StarterTokenFile { StarterTokenFile(storeFolder: store) }

  init() throws {
    let folder = home + "/project"
    try write(support + "/bin/commline-starter", "program", mode: 0o755)
    try write(support + "/store/commline.sqlite", "")
    try write(support + "/store/owner.token", "owner\n")
    try write(home + "/reader.token", "agent\n")
    let binding: [String: Any] = [
      "client": "claude-code", "folder": folder,
      "commline": [
        "name": "reader", "binary": "/bin/commline", "store": support + "/store",
        "token_file": home + "/reader.token", "state_dir": home + "/state",
      ],
    ]
    try write(home + "/.config/agent-mail/wake.json", json(["version": 1, "agents": [binding]]))
    var hooks: [String: Any] = [:]
    for entry in try HookEntries.of(.claudeCode, home: home) {
      hooks[entry.event] = [try JSONSerialization.jsonObject(with: entry.entry)]
    }
    try write(folder + "/.claude/settings.json", json(["hooks": hooks]))
  }

  deinit { try? FileManager.default.removeItem(atPath: home) }

  private func json(_ object: Any) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
  }

  func write(_ path: String, _ text: String, mode: Int = 0o600) throws {
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try #require(
      FileManager.default.createFile(
        atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: mode]))
  }

  /// A second line of the hook bindings, before the one of `team/reader`.
  func addBinding(name: String, token: String) throws {
    try write(home + "/\(name).token", token)
    let path = home + "/.config/agent-mail/wake.json"
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    var document = try #require(
      try JSONSerialization.jsonObject(with: data) as? [String: Any])
    var agents = try #require(document["agents"] as? [[String: Any]])
    var other = try #require(agents.first)
    var channel = try #require(other["commline"] as? [String: Any])
    channel["name"] = name
    channel["token_file"] = home + "/\(name).token"
    other["commline"] = channel
    other["folder"] = home + "/\(name)"
    agents.insert(other, at: 0)
    document["agents"] = agents
    try write(path, json(document))
  }

  @discardableResult
  func run(_ words: [String]) -> Int32 {
    output = ""
    errors = ""
    let service = self.service
    let terminal = self.terminal
    let answer = self.answer
    let asked = Asked()
    let host = SystemHostCommands(
      executableFolder: URL(fileURLWithPath: home),
      defaultHome: URL(fileURLWithPath: home, isDirectory: true), launchd: launchd,
      connect: { _ in FakeConnection { try service.answer($0) } },
      hasTerminal: { terminal },
      askPerson: { question in
        asked.add(question)
        return answer
      })
    let status = CommandRunner(
      connect: { _ in FakeConnection { try service.answer($0) } },
      tokenReader: TokenReader(standardInput: { nil }),
      standardOutput: { self.output += $0 + "\n" }, standardError: { self.errors += $0 + "\n" },
      host: host
    ).run(words)
    self.asked = asked.questions
    return status
  }

  func writeState(_ reader: (state: String, reason: String)?, age: TimeInterval = 0) throws {
    let written = Int64((Date().timeIntervalSince1970 - age) * 1000)
    var agents: [String: Any] = [:]
    if let reader { agents["id-1"] = ["state": reader.state, "reason": reader.reason] }
    try write(
      store.path + "/start/state.json",
      json(["version": 1, "written_at_ms": written, "stopped": false, "agents": agents]))
  }

  @discardableResult
  func enable() -> Int32 { run(["autostart", "enable", "--agent", "team/reader"]) }
}

struct WakeSwitchCommandTests {
  @Test func test_enable_afterTheTypedYes_makesEverythingWakingNeeds() throws {
    let world = try WakeWorld()

    let status = world.enable()

    #expect(status == 0, "\(world.errors)")
    let consent = try #require(try world.consents.entries().first, "switched on")
    #expect(consent.agent.rawValue == "id-1", "this agent")
    #expect(consent.madeRules == ["family:team"], "its own family, made now")
    #expect(world.service.ruleSources == ["family:team"], "the right")
    #expect(world.token.exists, "the token of the starter")
    #expect(world.launchd.calls.contains("bootstrap"), "the job is loaded")
    #expect(!world.output.contains("starter-secret"), "the token is not shown")
  }

  /// A person who does not know that commline waits takes the silence for a failure and closes the session.
  @Test func test_enable_saysAfterTheYesHowLongCommlineWaits() throws {
    let world = try WakeWorld()

    world.enable()

    let quiet = Int(StartTimes.quiet) / 60
    let letter = Int(StartTimes.letter) / 60
    #expect(
      world.output.contains("woken only after about \(quiet) minutes of silence"),
      "the silence before a wake: \(world.output)")
    #expect(
      world.output.contains("a letter waits at least \(letter) minute"),
      "the age of a letter: \(world.output)")
  }

  @Test func test_enable_saysBeforeAskingWhatTheYesAllows() throws {
    let world = try WakeWorld()
    world.answer = "no"

    world.enable()

    for part in [
      "one fixed line", "family team", "team/reader", "nobody watches",
      "less than 55 minutes ago", "reads the whole conversation again",
      "$0.05 soon and $0.30 later",
      "our estimate", "this agent: 11 soon, 3 later", "all agents: 22 soon, 7 later", "$8.00",
      "160 soon or 26 later", "usage credits", "not documented", "mail-wake",
      "autostart disable", "autostart stop",
    ] {
      #expect(world.output.contains(part), "the screen says \(part): \(world.output)")
    }
    #expect(world.asked.count == 1, "one question")
    let lower = world.output.lowercased()
    #expect(!lower.contains("warm") && !lower.contains("cold"), "no words of ours: \(lower)")
  }

  @Test(arguments: ["no", "y", "", "YES please"])
  func test_enable_withoutTheWordYes_changesNothing(answer: String) throws {
    let world = try WakeWorld()
    world.answer = answer

    #expect(world.enable() != 0, "not switched on")

    #expect(try world.consents.entries().isEmpty, "nobody")
    #expect(world.service.ruleSources.isEmpty, "no right")
    #expect(!world.token.exists, "no token")
    #expect(!world.launchd.calls.contains("bootstrap"), "no job")
  }

  @Test func test_enable_withoutATerminal_asksNothingAndChangesNothing() throws {
    let world = try WakeWorld()
    world.terminal = false

    #expect(world.enable() != 0, "an agent cannot switch itself on")

    #expect(world.asked.isEmpty, "nothing asked")
    #expect(try world.consents.entries().isEmpty, "nobody")
    #expect(world.errors.contains("terminal"), "says why: \(world.errors)")
  }

  @Test func test_enable_anAgentThatIsNotReady_isRefusedWithTheWayOut() throws {
    let world = try WakeWorld()
    try world.write(world.home + "/.config/agent-mail/wake.json", #"{"version":1,"agents":[]}"#)

    #expect(world.enable() != 0, "refused")

    #expect(world.errors.contains("mail-hook bind"), "the way out: \(world.errors)")
    #expect(world.asked.isEmpty, "no screen")
  }

  @Test(arguments: ["start_rule.add", "starter.issue"])
  func test_enable_thatFailsHalfWay_takesBackWhatItMade(operation: String) throws {
    let world = try WakeWorld()
    world.service.fail(operation)

    #expect(world.enable() != 0, "failed")

    #expect(try world.consents.entries().isEmpty, "nobody is switched on")
    #expect(world.service.ruleSources.isEmpty, "no right is left")
    #expect(!world.token.exists, "no token")
  }

  @Test func test_disable_takesBackWhatEnableMadeAndNamesWhatItLeaves() throws {
    let world = try WakeWorld()
    world.service.allowByHand("principal", "other")
    world.enable()

    let status = world.run(["autostart", "disable", "--agent", "team/reader"])

    #expect(status == 0, "\(world.errors)")
    #expect(try world.consents.entries().isEmpty, "off")
    #expect(world.service.ruleSources == ["principal:other"], "the hand-made right stays")
    #expect(world.output.contains("principal:other"), "and is named: \(world.output)")
    #expect(!world.token.exists, "the last agent: no token")
    #expect(world.service.operations.contains("starter.revoke"), "revoked")
  }

  @Test func test_disable_withoutTheService_doesTheLocalPartAndTheNextRunEndsIt() throws {
    let world = try WakeWorld()
    world.enable()
    world.service.goDown()

    #expect(world.run(["autostart", "disable", "--all"]) != 0, "something is left")

    #expect(try world.consents.entries().isEmpty, "off at once")
    #expect(world.token.exists, "kept until the service takes the token back")
    #expect(world.errors.contains("run this again"), "says what is left: \(world.errors)")
    world.service.comeBack()
    #expect(world.run(["autostart", "disable", "--all"]) == 0, "\(world.errors)")
    #expect(world.service.ruleSources.isEmpty, "the right is gone too")
  }

  @Test func test_disable_anAgentThatWasNotOn_saysSo() throws {
    let world = try WakeWorld()

    #expect(world.run(["autostart", "disable", "--agent", "team/reader"]) == 0, "\(world.errors)")

    #expect(world.output.contains("was not"), "\(world.output)")
  }

  // MARK: - status and state

  @Test(arguments: [
    ("held", "no_session", "next turn"), ("held", "no_turn_yet", "next turn"),
    ("held", "background_work", "background"), ("held", "no_socket", "resume the session"),
    ("ready", "", "nothing to do"),
  ])
  func test_status_saysForEachEnabledAgentWhatToDo(state: String, reason: String, todo: String)
    throws
  {
    let world = try WakeWorld()
    world.enable()
    try world.writeState((state, reason))

    #expect(world.run(["autostart", "status"]) == 0, "\(world.errors)")

    let line = world.output.split(separator: "\n").first { $0.contains("team/reader") } ?? ""
    #expect(
      line.contains(state) && line.contains(reason.isEmpty ? "ready" : reason),
      "the code: \(world.output)")
    #expect(line.contains(todo), "what to do: \(world.output)")
  }

  @Test func test_status_anAgentTheRunnerDoesNotList_saysWhenItCanBeWoken() throws {
    let world = try WakeWorld()
    world.enable()
    try world.writeState(nil)

    world.run(["autostart", "status"])

    #expect(world.output.contains("off"), "\(world.output)")
    #expect(world.output.contains("next turn"), "\(world.output)")
  }

  @Test func test_status_asJSON_carriesTheCodeOfEachEnabledAgent() throws {
    let world = try WakeWorld()
    world.enable()
    try world.writeState(("held", "no_turn_yet"))

    world.run(["autostart", "status", "--json"])

    for part in [#""agent":"id-1""#, #""state":"held""#, #""reason":"no_turn_yet""#, #""todo":"#] {
      #expect(world.output.contains(part), "\(part): \(world.output) \(world.errors)")
    }
  }

  @Test func test_state_needsNeitherTheServiceNorAToken() throws {
    let world = try WakeWorld()
    try world.writeState(("ready", "x"))
    world.service.goDown()
    try FileManager.default.removeItem(atPath: world.store.path + "/owner.token")

    #expect(world.run(["autostart", "state", "--json"]) == 0, "\(world.errors)")

    #expect(
      world.output
        == #"{"agents":[{"agent":"id-1","reason":"x","state":"ready"}],"known":true,"#
        + #""stopped":false,"version":1}"# + "\n")
    #expect(world.service.operations.isEmpty, "nothing was asked")
  }

  @Test func test_state_ofAnOldFile_isNotKnown() throws {
    let world = try WakeWorld()
    try world.writeState(("ready", "x"), age: 600)

    world.run(["autostart", "state", "--json"])

    #expect(world.output.contains(#""known":false"#), "\(world.output)")
    #expect(world.output.contains(#""agents":[]"#), "nobody is ready: \(world.output)")
  }

  // MARK: - an agent that is taken away

  @Test func test_disablingThePrincipal_leavesNoConsentAndNoToken() throws {
    let world = try WakeWorld()
    world.enable()

    let status = world.run([
      "principal", "disable", "id-1", "--store", world.store.path, "--token-file",
      world.store.path + "/owner.token",
    ])

    #expect(status == 0, "\(world.errors)")
    #expect(try world.consents.records().isEmpty, "not even an entry that is off")
    #expect(world.service.ruleSources.isEmpty, "the right it was given")
    #expect(!world.token.exists, "nobody is left to wake")
  }

  @Test func test_setupUndo_forgetsAnAgentThatIsNoLongerEnabled() throws {
    let world = try WakeWorld()
    world.enable()
    _ = try world.service.answer(WireRequest(token: "owner", operation: "principal.disable"))

    world.run(["setup", "undo"])

    #expect(try world.consents.records().isEmpty, "\(world.output) \(world.errors)")
  }

  // MARK: - setup doctor

  private func healthy() throws -> WakeWorld {
    let world = try WakeWorld()
    world.enable()
    let plist = world.home + "/Library/LaunchAgents/com.commline.starter.plist"
    world.launchd.holds(
      LoadedJob(plistPath: plist, programPath: world.support + "/bin/commline-starter"))
    try world.writeState(nil)
    return world
  }

  private func problems(_ world: WakeWorld) -> [String] {
    world.run(["setup", "doctor", "--json"])
    return world.output.components(separatedBy: "{").filter { $0.contains(#""state":"problem""#) }
  }

  @Test func test_doctor_ofAWorkingSetup_hasNoProblem() throws {
    let world = try healthy()

    #expect(problems(world).isEmpty, "\(world.output) \(world.errors)")
    #expect(world.output.contains(#""id":"wake.agent""#), "the agent was looked at")
  }

  @Test(arguments: [
    "wake.right", "wake.job", "wake.state", "wake.token", "wake.consent", "wake.agent",
  ])
  func test_doctor_namesEachThingThatKeepsWakingFromWorking(id: String) throws {
    let world = try healthy()
    switch id {
    case "wake.right":
      _ = try world.service.answer(
        WireRequest(token: "owner", operation: "start_rule.remove", arguments: ["id": .integer(1)]))
    case "wake.job": world.launchd.forget()
    case "wake.state": try world.writeState(nil, age: 600)
    case "wake.token": world.service.fail("start.waiting")
    case "wake.consent":
      try world.consents.switchOff(PrincipalID("id-1"))
      try world.consents.forget(PrincipalID("id-1"))
    default: try world.write(world.home + "/project/.claude/settings.json", "{}")
    }

    let found = problems(world)

    #expect(found.contains { $0.contains(id) }, "\(id): \(world.output) \(world.errors)")
  }

  @Test func test_doctor_ofAMachineThatNeverWokeAnyone_saysNothingAboutIt() throws {
    let world = try WakeWorld()

    world.run(["setup", "doctor", "--json"])

    #expect(!world.output.contains("wake."), "\(world.output)")
  }

  // MARK: - what a half done run leaves

  @Test func test_disable_whenTheRevokeFails_keepsTheFileAndTheNextRunRevokes() throws {
    let world = try WakeWorld()
    world.enable()
    world.service.fail("starter.revoke")

    #expect(world.run(["autostart", "disable", "--all"]) != 0, "something is left")
    #expect(world.token.exists, "so that a later run knows there is a token to take back")

    world.service.recover()
    #expect(world.run(["autostart", "disable", "--all"]) == 0, "\(world.errors)")
    #expect(!world.token.exists, "gone after the revoke")
  }

  @Test func test_enable_again_takesBackWhatItMadeAndTheNewListDoesNotName() throws {
    let world = try WakeWorld()
    world.run(["autostart", "enable", "--agent", "team/reader", "--from-family", "other"])
    world.service.allowByHand("principal", "other")

    #expect(world.enable() == 0, "\(world.errors)")

    #expect(
      world.service.ruleSources.sorted() == ["family:team", "principal:other"],
      "the earlier family is gone, the right given by hand stays")
    #expect(world.output.contains("principal:other"), "and the screen names it: \(world.output)")
    #expect(!world.output.contains("family other"), "not what is taken back: \(world.output)")
  }

  @Test func test_enable_whenTheJobCannotBeLoaded_leavesNoPlist() throws {
    let world = try WakeWorld()
    world.launchd.refuseBootstrap()

    #expect(world.enable() != 0, "failed")

    #expect(
      !FileManager.default.fileExists(
        atPath: world.home + "/Library/LaunchAgents/com.commline.starter.plist"),
      "an upgrade must not load what nobody switched on")
  }

  @Test func test_enable_thatFails_keepsTheRecordOfAnEarlierSwitchOff() throws {
    let world = try WakeWorld()
    world.enable()
    try world.consents.switchOff(PrincipalID("id-1"))
    world.service.fail("starter.issue")
    try world.token.remove()

    #expect(world.enable() != 0, "failed")

    let record = try #require(try world.consents.records().first, "still there")
    #expect(record.madeRules == ["family:team"], "what is to be taken back is still known")
    #expect(try world.consents.entries().isEmpty, "and it stays off")
  }

  @Test func test_enable_withANewToken_restartsAJobThatRuns() throws {
    let world = try WakeWorld()
    world.enable()
    let plist = world.home + "/Library/LaunchAgents/com.commline.starter.plist"
    world.launchd.holds(
      LoadedJob(plistPath: plist, programPath: world.support + "/bin/commline-starter"))
    try world.token.remove()

    #expect(world.enable() == 0, "\(world.errors)")

    #expect(world.launchd.calls.contains("bootout"), "the old one holds the old token")
  }

  @Test func test_principalDisable_asJSON_printsOnlyTheDocument() throws {
    let world = try WakeWorld()
    world.enable()

    world.run([
      "principal", "disable", "id-1", "--store", world.store.path, "--token-file",
      world.store.path + "/owner.token", "--json",
    ])

    #expect(world.output.split(separator: "\n").count == 1, "\(world.output)")
  }

  @Test func test_disableAll_oneAgentThatFails_doesNotKeepTheOthersOn() throws {
    let world = try WakeWorld()
    world.enable()
    try world.consents.add(PrincipalID("id-2"), madeRules: [])
    let sessions = world.store.path + "/start/sessions"
    try world.write(sessions + "/x.json.99999999.new", "")
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: sessions)
    defer {
      do {
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sessions)
      } catch { Issue.record(error) }
    }

    world.run(["autostart", "disable", "--all"])

    #expect(try world.consents.entries().isEmpty, "\(world.errors)")
  }

  @Test func test_disable_byNameWithoutTheService_saysHowToDoItAnyway() throws {
    let world = try WakeWorld()
    world.enable()
    world.service.goDown()

    #expect(world.run(["autostart", "disable", "--agent", "team/reader"]) != 0, "not done")

    #expect(world.errors.contains("--all"), "the way that works without it: \(world.errors)")
  }

  @Test func test_doctor_ofARightNobodySwitchedOn_namesTheCommandThatRemovesIt() throws {
    let world = try healthy()
    world.service.allowByHand("principal", "other")
    try world.consents.forget(PrincipalID("id-1"))

    world.run(["setup", "doctor", "--json"])

    #expect(world.output.contains("autostart disallow 1"), "\(world.output)")
  }

  @Test func test_enable_besideAStaleBindingOfAnotherAgent_stillWorks() throws {
    let world = try WakeWorld()
    try world.addBinding(name: "old", token: "stale\n")

    #expect(world.enable() == 0, "\(world.errors)")
  }
}
