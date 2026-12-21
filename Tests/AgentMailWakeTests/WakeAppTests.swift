import AgentMailHook
import AgentMailKit
import AgentMailNotifierExchange
import AgentMailTestSupport
import AgentMailWake
import AgentMailWakeState
import Foundation
import Testing

private struct ShownNotifier: Notifier {
  var outcome: NotifyOutcome = .shown
  func allowedSince(_ date: Date) -> Bool { false }

  func show(_ notice: WakeNotice) async -> NotifyOutcome { outcome }
}

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func agent(_ name: String, family: String, id: String? = nil) -> String {
  let channel =
    id.map {
      #","commline":{"principal_id":"\#($0)","binary":"/b/commline","store":"/s","token_file":"/t/\#(name)"}"#
    } ?? ""
  return """
    "\(name)":{"family":"\(family)","mode":"\(id == nil ? "file" : "commline")","state_dir":"/state/\(name)",
    "file":{"format":"markdown-headers","arrow":"->","mailbox":"/box/\(name)","role":"R\(name)","seen":"/box/\(name).seen","lock":"/box/\(name).lock"}\(channel)}
    """
}

private struct World {
  let folder = TemporaryFolder()
  var home: String { folder.path }
  var paths: WakePaths { WakePaths(home: home) }

  func app(
    agents: String = "", families: String = #""f":{},"g":{}"#,
    notifier: ShownNotifier = ShownNotifier(), permission: NotificationPermission? = nil
  ) throws -> WakeApp {
    let master = try MasterFile.parse(
      Data(#"{"version":1,"families":{\#(families)},"agents":{\#(agents)}}"#.utf8))
    try FileManager.default.createDirectory(
      atPath: paths.settingsDir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    return WakeApp(
      WakeAppDependencies(
        paths: paths, now: { now }, notifier: notifier, loadMaster: { master },
        permission: { permission }))
  }

  func config() throws -> WakeConfig {
    try #require(try WakeConfigStore(path: paths.wakeConfig).load(), "wake.json exists")
  }
}

struct WakeAppTests {
  @Test func test_status_saysWhatMacOSAllows_andWhatToDo() async throws {
    let cases: [(NotificationPermission.Authorization?, NotificationPermission.Style, String)] = [
      (nil, .none, "not asked yet: run `commline mail-wake enable`"),
      (.notDetermined, .none, "not asked yet"),
      (.denied, .none, "refused: System Settings, Notifications, commline"),
      (.authorized, .none, "nothing is shown on screen"),
      (.provisional, .banner, "choose Banners or Alerts"),
      (.authorized, .alert, "notifications: allowed (read "),
    ]
    for (authorization, style, expected) in cases {
      let read = authorization.map {
        NotificationPermission(authorization: $0, style: style, previews: .never, readAtMs: 0)
      }

      let result = try await World().app(permission: read).run(["status"])

      #expect(result.stdout.contains(expected), "\(String(describing: read)): \(result.stdout)")
    }
  }

  @Test func test_statusAsJSON_carriesThePermission() async throws {
    let read = NotificationPermission(
      authorization: .denied, style: .none, previews: .whenUnlocked, readAtMs: 5)

    let result = try await World().app(permission: read).run(["status", "--json"])

    #expect(result.stdout.contains(#""authorization":"denied""#), "what: \(result.stdout)")
    #expect(result.stdout.contains(#""read_at_ms":5"#), "and when")
  }

  @Test func test_notifyTest_thatFails_saysWhatToDo() async throws {
    let cases = [
      ("permission_not_asked", "commline mail-wake enable"),
      ("permission_denied", "System Settings, Notifications, commline"),
      ("not_installed", "commline install"),
    ]
    for (category, expected) in cases {
      let app = try World().app(notifier: ShownNotifier(outcome: .failed(category: category)))

      let result = await app.run(["notify-test"])

      #expect(result.stderr.contains(expected), "\(category): \(result.stderr)")
    }
  }

  @Test func test_pausingEverythingForever_isWrittenToWakeJson() async throws {
    let world = World()

    let result = try await world.app().run(["pause", "--all", "--forever"])

    #expect(result.status == 0, "done: \(result.stderr)")
    #expect(try world.config().notifications.pausedAll == .forever, "everything, forever")
  }

  @Test func test_aPauseForALength_endsThatLongAfterNow() async throws {
    let world = World()

    _ = try await world.app().run(["pause", "--family", "f", "--for", "2h"])

    #expect(
      try world.config().notifications.pausedFamilies["f"] == .until(now.addingTimeInterval(7200)),
      "two hours from now")
  }

  @Test func test_anAgent_isStoredByItsPrincipalId_orByFamilyAndName() async throws {
    let world = World()
    let agents = agent("alice", family: "f", id: "pid-1") + "," + agent("bob", family: "f")
    let app = try world.app(agents: agents)

    _ = await app.run(["pause", "--agent", "alice", "--forever"])
    _ = await app.run(["pause", "--agent", "bob", "--forever"])

    #expect(
      try world.config().notifications.pausedAgents.keys.sorted() == ["f/bob", "pid-1"],
      "the id of a commline agent, family/name of a file agent, never a bare name")
  }

  @Test func test_aWordThatNamesTwoAgents_isRefusedUntilTheFamilyIsGiven() async throws {
    let world = World()
    // The name of one agent is the principal id of another.
    let agents = agent("pid-2", family: "g") + "," + agent("alice", family: "f", id: "pid-2")
    let app = try world.app(agents: agents)

    let refused = await app.run(["pause", "--agent", "pid-2", "--forever"])
    let given = await app.run(["pause", "--agent", "pid-2", "--family", "g", "--forever"])

    #expect(refused.status == 3, "ambiguous: refused")
    #expect(refused.stderr.contains("--family"), "and it says what to add")
    #expect(given.status == 0, "with the family it is clear")
    #expect(
      try world.config().notifications.pausedAgents.keys.sorted() == ["g/pid-2"], "stored whole")
  }

  @Test func test_anUnknownAgentOrFamily_isRefusedAndNothingIsWritten() async throws {
    let world = World()
    let app = try world.app(agents: agent("alice", family: "f"))

    let noAgent = await app.run(["pause", "--agent", "nobody", "--forever"])
    let noFamily = await app.run(["pause", "--family", "nowhere", "--forever"])
    let wrongFamily = await app.run(["pause", "--agent", "alice", "--family", "g", "--forever"])

    #expect(
      [noAgent.status, noFamily.status, wrongFamily.status] == [3, 3, 3], "all three are refused")
    #expect(!FileManager.default.fileExists(atPath: world.paths.wakeConfig), "wake.json untouched")
  }

  @Test func test_resume_removesOnlyWhatWasPaused() async throws {
    let world = World()
    let app = try world.app(agents: agent("alice", family: "f"))
    _ = await app.run(["pause", "--all", "--forever"])
    _ = await app.run(["pause", "--family", "f", "--forever"])

    let result = await app.run(["resume", "--family", "f"])

    let settings = try world.config().notifications
    #expect(result.status == 0, "done")
    #expect(settings.pausedFamilies.isEmpty, "the family is back")
    #expect(settings.pausedAll == .forever, "everything is still paused")
  }

  @Test func test_resumeOfEverything_andOfOneFamily_touchOnlyTheirOwn() async throws {
    let world = World()
    let app = try world.app()
    _ = await app.run(["pause", "--all", "--forever"])
    _ = await app.run(["pause", "--family", "f", "--forever"])
    _ = await app.run(["pause", "--family", "g", "--forever"])

    _ = await app.run(["resume", "--family", "f"])
    #expect(
      try world.config().notifications.pausedFamilies.keys.sorted() == ["g"], "g stays paused")
    _ = await app.run(["resume", "--all"])
    #expect(try world.config().notifications.pausedAll == nil, "everything is resumed")
    #expect(
      try world.config().notifications.pausedFamilies.keys.sorted() == ["g"], "and g still is")
  }

  @Test func test_moreThanThePauseLimit_isRefused() async throws {
    let world = World()
    let app = try world.app()
    let many = (0..<WakeLimits.pauseEntries).map { "\"a\($0)\":\"forever\"" }.joined(separator: ",")
    world.folder.write(
      ".config/agent-mail/wake.json",
      #"{"version":1,"agents":[],"notifications":{"paused":{"agents":{\#(many)}}}}"#)

    let result = await app.run(["pause", "--family", "f", "--forever"])

    #expect(result.status == 3, "refused: \(result.stderr)")
    #expect(try world.config().notifications.pausedFamilies.isEmpty, "nothing was added")
  }

  @Test func test_aPauseKeepsAgentsAndUnknownKeysOfWakeJson() async throws {
    let world = World()
    let app = try world.app()
    try FileManager.default.createDirectory(
      atPath: world.paths.settingsDir, withIntermediateDirectories: true)
    world.folder.write(
      ".config/agent-mail/wake.json",
      #"{"version":1,"agents":[{"client":"codex","folder":"/a","facade":{"name":"x"}}],"future":7}"#
    )

    _ = await app.run(["pause", "--all", "--forever"])

    let text = try String(contentsOfFile: world.paths.wakeConfig, encoding: .utf8)
    #expect(try world.config().agents.count == 1, "the binding is kept")
    #expect(text.contains("\"future\""), "a key this version does not know is kept")
  }

  @Test func test_aBrokenNotificationsField_isNotOverwritten() async throws {
    let world = World()
    let app = try world.app()
    world.folder.write(
      ".config/agent-mail/wake.json",
      #"{"version":1,"agents":[],"notifications":{"detail":"loud"}}"#)

    let result = await app.run(["pause", "--all", "--forever"])

    let text = try String(contentsOfFile: world.paths.wakeConfig, encoding: .utf8)
    #expect(result.status == 3, "refused")
    #expect(text.contains("loud"), "what the person wrote is still there")
  }

  @Test func test_aLengthThatOverflows_isAUsageErrorAndNotACrash() async throws {
    let world = World()
    let app = try world.app()

    let huge = await app.run(["pause", "--all", "--for", "999999999999999999d"])
    let seconds = await app.run(["pause", "--all", "--for", "30s"])

    #expect(huge.status == 2, "usage error, not a trap: \(huge.stderr)")
    #expect(seconds.status == 2, "the document says minutes, hours or days: \(seconds.stderr)")
  }

  @Test func test_endedPausesAreNotKept() async throws {
    let world = World()
    let app = try world.app()
    _ = await app.run(["pause", "--family", "f", "--for", "1m"])
    let later = WakeApp(
      WakeAppDependencies(
        paths: world.paths, now: { now.addingTimeInterval(120) }, notifier: ShownNotifier(),
        loadMaster: {
          try MasterFile.parse(Data(#"{"version":1,"families":{"f":{}},"agents":{}}"#.utf8))
        }))

    _ = await later.run(["pause", "--all", "--for", "1h"])

    #expect(try world.config().notifications.pausedFamilies.isEmpty, "the ended pause is gone")
  }

  @Test(arguments: [
    [], ["pause"], ["pause", "--all"], ["pause", "--forever"], ["pause", "--for", "5m"],
    ["pause", "--all", "--for", "5m", "--forever"],
    ["pause", "--all", "--family", "f", "--forever"],
    ["pause", "--family", "--forever"], ["pause", "--agent", "a", "--for", "0m"],
    ["pause", "--agent", "a", "--for", "5"], ["pause", "--agent", "a", "--for", "5w"],
    ["pause", "--agent", "a", "--for", "-5m"], ["pause", "--agent", "a", "--for", "400d"],
    ["pause", "--all", "--forever", "--forever"], ["pause", "--all", "--forever", "extra"],
    ["resume"], ["resume", "--all", "--forever"], ["status", "--verbose"], ["run", "now"],
    ["detail"], ["detail", "loud"], ["explode"],
  ])
  func test_aBadCommandLine_isAUsageErrorAndChangesNothing(arguments: [String]) async throws {
    let world = World()

    let result = try await world.app().run(arguments)

    #expect(result.status == 2, "usage error: \(arguments) \(result.stderr)")
    #expect(!FileManager.default.fileExists(atPath: world.paths.wakeConfig), "nothing written")
  }

  @Test func test_theDetail_isWritten() async throws {
    let world = World()

    let result = try await world.app().run(["detail", "minimal"])

    #expect(result.status == 0, "done")
    #expect(try world.config().notifications.detail == .minimal, "minimal")
  }

  @Test func test_notifyTest_reportsWhetherTheNotificationWasShown() async throws {
    let world = World()
    let shown = try await world.app().run(["notify-test"])
    let failed = try await world.app(
      notifier: ShownNotifier(outcome: .failed(category: "notifier_failed"))
    )
    .run(["notify-test"])

    #expect(shown.status == 0, "shown")
    #expect(failed.status == 1, "not shown is a failure")
    #expect(failed.stderr.contains("notifier_failed"), "the category, for the person to look up")
  }

  @Test func test_status_saysWhichFamilyHasNoObserverToken() async throws {
    let world = World()
    let agent =
      #""a":{"family":"f","mode":"commline","state_dir":"/s/a","commline":{"principal_id":"p1","binary":"/b/commline","store":"/st","token_file":"/t/a"}}"#
    let app = try world.app(agents: agent)

    let text = await app.run(["status"]).stdout
    let json = await app.run(["status", "--json"]).stdout

    #expect(text.contains("not watched: family f has no observer_token_file"), "\(text)")
    #expect(json.contains("family f has no observer_token_file"), "and the document says it too")
  }

  @Test func test_status_showsTheLastNotificationThatCouldNotBeShown() async throws {
    let world = World()
    let app = try world.app()
    var state = WakeState()
    state.notifier = NotifierFailure(category: "notifier_failed", at: now)
    try FileManager.default.createDirectory(
      atPath: world.paths.folder, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try WakeStateStore(path: world.paths.state).save(state)

    let text = await app.run(["status"]).stdout
    let json = await app.run(["status", "--json"]).stdout

    #expect(
      text.contains("problem: the last notification could not be shown (notifier_failed)"),
      "\(text)")
    #expect(json.contains(#""notifier":{"at_ms""#), "the document has it: \(json)")
  }

  @Test func test_status_saysAnUnreadableStateFile_andNotJustNotRunning() async throws {
    let world = World()
    let app = try world.app()
    try FileManager.default.createDirectory(
      atPath: world.paths.folder, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try Data("{ nonsense".utf8).write(to: URL(fileURLWithPath: world.paths.state))
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: world.paths.state)

    let text = await app.run(["status"]).stdout

    #expect(text.contains("problem: the state file"), "\(text)")
  }

  @Test func test_status_withAnUnreadableHeartbeat_doesNotClaimThatItIsStopped() async throws {
    let world = World()
    let app = try world.app()
    try FileManager.default.createDirectory(
      atPath: world.paths.folder, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try Data("{ nonsense".utf8).write(to: URL(fileURLWithPath: world.paths.heartbeat))
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: world.paths.heartbeat)

    let text = await app.run(["status"]).stdout

    #expect(text.hasPrefix("mail-wake: unknown"), "not 'not running': \(text)")
    #expect(!text.contains("start it with"), "no advice to start what may be running: \(text)")
  }

  @Test func test_statusJSON_withAnUnreadableHeartbeat_saysRunningIsUnknown() async throws {
    let world = World()
    let app = try world.app()
    try FileManager.default.createDirectory(
      atPath: world.paths.folder, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try Data("{ nonsense".utf8).write(to: URL(fileURLWithPath: world.paths.heartbeat))
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: world.paths.heartbeat)

    let text = await app.run(["status", "--json"]).stdout
    let object = try #require(
      try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])

    #expect(object["running"] is NSNull, "unknown is null, not false: \(text)")
  }

  @Test func test_status_saysNotRunningAndHowToStartIt() async throws {
    let world = World()

    let result = try await world.app().run(["status"])

    #expect(result.status == 0, "status itself works")
    #expect(result.stdout.contains("not running"), "it is not")
    #expect(result.stdout.contains("commline mail-wake enable"), "and how to start it")
  }

  @Test func test_status_listsPauses_andSaysRunningWhenTheHeartbeatIsFresh() async throws {
    let world = World()
    let app = try world.app()
    _ = await app.run(["pause", "--all", "--forever"])
    try HeartbeatFile(path: world.paths.heartbeat).write(at: now)

    let text = await app.run(["status"]).stdout
    let json = await app.run(["status", "--json"]).stdout

    #expect(text.contains("mail-wake: running"), "alive")
    #expect(text.contains("paused, everything: forever"), "the pause is listed")
    let object = try #require(
      JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], "JSON")
    #expect(object["running"] as? Bool == true, "machine readable too")
    #expect(object["version"] as? Int == 1, "a versioned document")
  }

  @Test func test_status_saysInItsFirstLineWhenItWatchesNobody_andWhoItWatchesOtherwise()
    async throws
  {
    let world = World()
    let app = try world.app()
    try HeartbeatFile(path: world.paths.heartbeat).write(at: now)
    var state = WakeState()
    state.lastTick = now
    try WakeStateStore(path: world.paths.state).save(state)

    let nobody = await app.run(["status"]).stdout
    let nobodyJson = await app.run(["status", "--json"]).stdout
    state.watch.agents = 3
    state.watch.commline = 2
    state.watch.file = 1
    state.watch.families = ["f": 3]
    state.watch.reasons = ["no_observer_token commline:g"]
    try WakeStateStore(path: world.paths.state).save(state)
    let some = await app.run(["status"]).stdout

    #expect(
      nobody.hasPrefix("mail-wake: running, but it watches no agent"), "not plainly running")
    let object = try #require(
      JSONSerialization.jsonObject(with: Data(nobodyJson.utf8)) as? [String: Any], "JSON")
    #expect(object["running"] as? Bool == false, "the document does not say running either")
    #expect(some.hasPrefix("mail-wake: running\n"), "with agents it is running")
    #expect(some.contains("watching 3 agents: commline 2, files 1"), "the counts")
    #expect(some.contains("  family f: 3"), "per family")
    #expect(some.contains("not watched: no_observer_token commline:g"), "and the reason")
  }
}
