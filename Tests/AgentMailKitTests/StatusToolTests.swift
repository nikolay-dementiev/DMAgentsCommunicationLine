import AgentMailShared
import AgentMailApplication
import AgentMailHook
import AgentMailKit
import AgentMailWakeState
import AgentMailTestSupport
import Foundation
import Testing

@Suite struct StatusToolTests {
  /// Answers the first inbox listing as a call that ran out of time, as the process runner does
  /// when it ends a child at its deadline; every other call goes to the real program.
  private final class TimingOutOnce: ProcessRunner, @unchecked Sendable {
    private let inner: any ProcessRunner
    private let lock = NSLock()
    private var spent = false

    init(_ inner: any ProcessRunner) { self.inner = inner }

    func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
      let isFirstListing = lock.withLock { () -> Bool in
        guard spec.arguments.contains("inbox"), !spent else { return false }
        spent = true
        return true
      }
      if isFirstListing {
        return ProcessResult(
          status: 143, stdout: Data(), stderr: Data(), timedOut: true, truncated: false)
      }
      return try await inner.run(spec, timeout: timeout)
    }
  }

  private func status(
    _ family: RealFamily, _ extra: [String] = ["--json"], timeout: Int = Int(hangGuard),
    firstListingTimesOut: Bool = false
  ) async throws -> KitResult {
    let directory = try family.writeSettings()
    var dependencies = KitDependencies.live
    if firstListingTimesOut { dependencies.runner = TimingOutOnce(dependencies.runner) }
    dependencies.terminal = ScriptedTerminal()
    return await KitMain.execute(
      tool: .status,
      arguments: ["--settings-dir", directory, "--channel-timeout", String(timeout)] + extra,
      environment: [:], dependencies: dependencies)
  }

  private func document(_ result: KitResult) throws -> [String: Any] {
    try #require(
      try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
      "stdout is JSON: \(result.stdout) \(result.stderr)")
  }

  private func agent(_ document: [String: Any], _ name: String) throws -> [String: Any] {
    let agents = try #require(document["agents"] as? [[String: Any]], "agents")
    return try #require(agents.first { $0["name"] as? String == name }, "agent \(name)")
  }

  private func channel(_ agent: [String: Any], _ id: String) throws -> [String: Any] {
    let channels = try #require(agent["channels"] as? [[String: Any]], "channels")
    return try #require(channels.first { $0["id"] as? String == id }, "channel \(id)")
  }

  @Test func aHealthyFamilyShowsModesCountsAndExitsZero() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1)
    let result = try await status(family)
    #expect(result.status == 0, "clean: \(result.stderr) \(result.stdout)")
    let doc = try document(result)
    let bob = try agent(doc, "bob")
    #expect(bob["mode"] as? String == "dual", "mode")
    #expect(bob["family"] as? String == "fam", "family")
    #expect(try channel(bob, "file")["health"] as? String == "ok", "file health")
    #expect(try channel(bob, "commline")["health"] as? String == "ok", "commline health")
    #expect(try channel(bob, "file")["unhandled"] as? Int == 1, "one unhandled file entry")
    #expect(try channel(bob, "commline")["unhandled"] as? Int == 1, "one unhandled commline item")
    #expect(
      (bob["commline"] as? [String: Any])?["pending"] as? Int == 1, "pending from the directory")
    #expect((doc["findings"] as? [Any])?.isEmpty == true, "no findings")
  }

  @Test func aPlantedMissingCopyIsAFindingAndExitFour() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1, commline: false)
    let result = try await status(family)
    #expect(result.status == 4, "findings exit 4")
    let findings = try #require(try document(result)["findings"] as? [[String: Any]], "findings")
    #expect(findings.first?["kind"] as? String == "missing_commline_copy", "the kind")
    #expect(findings.first?["mail_id"] as? String == RealFamily.id1, "the Mail-Id")
  }

  @Test func theTextFormShowsTheFindingToo() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1, commline: false)
    let result = try await status(family, [])
    #expect(result.status == 4, "findings exit 4")
    #expect(result.stdout.contains("missing_commline_copy"), "named in the text")
    #expect(result.stdout.contains(RealFamily.id1), "with the Mail-Id")
    #expect(result.stdout.contains("bob"), "and the agent")
  }

  @Test func aStoppedCommlineDegradesOnlyThatChannelAndStillAnswers() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1)
    await family.service.stop()
    let result = try await status(family)
    #expect(result.status == 4, "a degraded channel exits 4")
    let bob = try agent(try document(result), "bob")
    #expect(try channel(bob, "commline")["health"] as? String == "degraded", "commline degraded")
    #expect(try channel(bob, "file")["health"] as? String == "ok", "the file channel still works")
    #expect(try channel(bob, "file")["unhandled"] as? Int == 1, "and counts its mail")
  }

  @Test func aCommlineCallThatRanOutOfTimeIsDegradedAndNamedAsTimedOut() async throws {
    let family = try await RealFamily()
    // The real hang of a program is covered where the limit is driven by hand; here the call comes
    // back as one that was ended at its deadline, so no limit has to pass.
    let result = try await status(family, ["--json"], firstListingTimesOut: true)
    #expect(result.status == 4, "degraded: \(result.stderr)")
    let alice = try agent(try document(result), "alice")
    #expect(try channel(alice, "commline")["health"] as? String == "degraded", "named as degraded")
    let detail = try channel(alice, "commline")["detail"] as? String ?? ""
    #expect(
      detail.contains("timed out"), "the call that ran out of time is named as such: \(detail)")
    #expect(try channel(alice, "file")["health"] as? String == "ok", "the other channel answers")
  }

  @Test func aRunningWaiterIsShown() async throws {
    let family = try await RealFamily()
    let lock = FlockWaiterLock(path: "\(family.folder.path)/state/bob/waiter.lock")
    let lease = try lock.acquire()
    #expect(lease != nil, "the test holds the waiter lock")
    let doc = try document(try await status(family))
    #expect((try agent(doc, "bob")["waiter"] as? [String: Any])?["running"] as? Bool == true, "bob")
    #expect(
      (try agent(doc, "alice")["waiter"] as? [String: Any])?["running"] as? Bool == false, "alice")
    withExtendedLifetime(lease) {}
  }

  @Test func theStartStateStandsBesideTheReach() async throws {
    let family = try await RealFamily()
    let before = try agent(try document(try await status(family)), "bob")
    let start = family.service.store + "/start"
    try FileManager.default.createDirectory(
      atPath: start, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let now = Int(Date().timeIntervalSince1970 * 1000)
    try Data(
      #"{"version":1,"written_at_ms":\#(now),"stopped":false,"agents":{}}"#.utf8
    ).write(to: URL(fileURLWithPath: start + "/state.json"))

    let after = try agent(try document(try await status(family)), "bob")

    #expect((before["start"] as? [String: Any])?["state"] as? String == "unknown", "no file")
    #expect((after["start"] as? [String: Any])?["state"] as? String == "off", "nothing for bob")
  }

  private func reach(_ doc: [String: Any], _ name: String) throws -> (String?, String?) {
    let value = try agent(doc, name)["reach"] as? [String: Any]
    return (value?["state"] as? String, value?["reason"] as? String)
  }

  private func statusWithHome(
    _ family: RealFamily, home: String, extra: [String] = ["--json"]
  ) async throws -> KitResult {
    let directory = try family.writeSettings()
    var dependencies = KitDependencies.live
    dependencies.terminal = ScriptedTerminal()
    return await KitMain.execute(
      tool: .status,
      arguments: ["--settings-dir", directory, "--channel-timeout", String(Int(hangGuard))] + extra,
      environment: ["HOME": home], dependencies: dependencies)
  }

  @Test func theReachOfAnAgentWithNoWaiterAndNoNotifierIsNoneAndSaysWhy() async throws {
    let family = try await RealFamily()
    let doc = try document(try await status(family))

    let (state, reason) = try reach(doc, "alice")

    #expect(state == "none", "nothing delivers the mail")
    #expect(reason == "mail-wake is not running", "and the reason is the missing notifier")
  }

  @Test func theReachIsNotifyWhenMailWakeIsAliveAndSeesTheAgent() async throws {
    let family = try await RealFamily()
    let home = TemporaryFolder()
    try HeartbeatFile(path: WakePaths(home: home.path).heartbeat).write(at: Date())

    let doc = try document(try await statusWithHome(family, home: home.path))

    #expect(try reach(doc, "alice").0 == "notify", "the person is told")
    #expect(try reach(doc, "bob").0 == "notify", "for a dual agent too")
  }

  @Test func aParkedWaiterWinsOverTheNotifier() async throws {
    let family = try await RealFamily()
    let home = TemporaryFolder()
    try HeartbeatFile(path: WakePaths(home: home.path).heartbeat).write(at: Date())
    let lease = try FlockWaiterLock(path: "\(family.folder.path)/state/bob/waiter.lock").acquire()
    defer { lease?.release() }

    let doc = try document(try await statusWithHome(family, home: home.path))

    #expect(try reach(doc, "bob").0 == "wakes", "a waiter delivers the mail")
    #expect(try reach(doc, "alice").0 == "notify", "the other agent is still told")
  }

  @Test func aPausedAgentHasNoReach() async throws {
    let family = try await RealFamily()
    let home = TemporaryFolder()
    try HeartbeatFile(path: WakePaths(home: home.path).heartbeat).write(at: Date())
    let directory = try family.writeSettings()
    var config = WakeConfig()
    config.notifications.pausedFamilies["fam"] = .forever
    try config.encoded().write(to: URL(fileURLWithPath: "\(directory)/wake.json"))

    let doc = try document(try await statusWithHome(family, home: home.path))

    #expect(try reach(doc, "alice") == ("none", "notifications are paused"), "paused family")
  }

  @Test func aWakeJsonThatCannotBeReadMeansNoReach() async throws {
    let family = try await RealFamily()
    let home = TemporaryFolder()
    try HeartbeatFile(path: WakePaths(home: home.path).heartbeat).write(at: Date())
    let directory = try family.writeSettings()
    try Data("{ not json".utf8).write(to: URL(fileURLWithPath: "\(directory)/wake.json"))

    let doc = try document(try await statusWithHome(family, home: home.path))

    #expect(
      try reach(doc, "alice").0 == "none", "mail-wake pauses everything then: so does the view")
  }

  @Test func theTextFormShowsTheReach() async throws {
    let family = try await RealFamily()

    let result = try await status(family, [])

    #expect(result.stdout.contains("reach none (mail-wake is not running)"), "\(result.stdout)")
  }

  @Test func theEventSummaryCountsTheLastHourAndShowsTheLastFailures() async throws {
    let family = try await RealFamily()
    let now = Int(Date().timeIntervalSince1970 * 1000)
    family.plantEvent(agent: "bob", atMs: now - 1000, kind: "wake_channel_failure", detail: "x")
    family.plantEvent(agent: "bob", atMs: now - 2000, kind: "settings_fallback", detail: "y")
    family.plantEvent(agent: "bob", atMs: now - 3_700_000, kind: "settings_fallback", detail: "old")
    let events = try #require(
      try agent(try document(try await status(family)), "bob")["events"] as? [String: Any],
      "events")
    #expect(
      (events["last_hour"] as? [String: Any])?["settings_fallback"] as? Int == 1,
      "only the recent fallback counts")
    #expect(events["last_wake_channel_failure_ms"] as? Int == now - 1000, "the last wake failure")
  }

  @Test func theFamilyOptionSelectsOneFamilyAndRejectsAnUnknownOne() async throws {
    let family = try await RealFamily()
    let known = try await status(family, ["--json", "--family", "fam"])
    #expect(known.status == 0, "a known family: \(known.stderr)")
    let unknown = try await status(family, ["--json", "--family", "ghost"])
    #expect(unknown.status == 2, "an unknown family is a usage error")
  }

  @Test func aFamilyGivenAsAWordSelectsThatFamily() async throws {
    let world = try ToolWorld()
    let result = await world.run(.status, ["fam", "--json"], terminal: ScriptedTerminal())
    #expect(result.status != 2, "the documented form mail-status <family> is accepted")
    let result2 = await world.run(.status, ["nope", "--json"], terminal: ScriptedTerminal())
    #expect(result2.status == 2, "an unknown family is a usage error")
  }

  // MARK: - A view that cannot be made is reported

  private struct NoView: Error, CustomStringConvertible {
    let description: String
  }

  @Test func anAgentWhoseViewCannotBeMadeIsDegradedWithTheReasonAndExitsFour() async throws {
    let family = try await RealFamily()
    let directory = try family.writeSettings()
    var dependencies = KitDependencies.live
    dependencies.terminal = ScriptedTerminal()
    dependencies.viewDocument = { master, name in
      if name == "bob" { throw NoView(description: "no view for bob") }
      return try master.viewDocument(for: name)
    }

    let result = await KitMain.execute(
      tool: .status,
      arguments: [
        "--settings-dir", directory, "--channel-timeout", String(Int(hangGuard)), "--json",
      ],
      environment: [:], dependencies: dependencies)

    #expect(result.status == 4, "degraded: \(result.stderr) \(result.stdout)")
    let degraded = try document(result)["degraded"] as? [[String: Any]] ?? []
    let entry = degraded.first { $0["agent"] as? String == "bob" && $0["channel"] is NSNull }
    #expect(entry != nil, "bob is named in a degraded entry: \(degraded)")
    #expect(
      (entry?["reason"] as? String)?.contains("no view for bob") == true,
      "the cause is kept: \(String(describing: entry?["reason"]))")
  }

  @Test func anEventLogThatCannotBeReadIsDegradedNotShownAsEmpty() async throws {
    let family = try await RealFamily()
    let log = family.folder.write("state/bob/events.jsonl", "{}\n")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: log)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: log) }

    let result = try await status(family)

    #expect(result.status == 4, "degraded: \(result.stderr) \(result.stdout)")
    let degraded = try document(result)["degraded"] as? [[String: Any]] ?? []
    #expect(
      degraded.contains {
        $0["agent"] as? String == "bob" && ($0["reason"] as? String)?.contains("events") == true
      }, "the unreadable event log is named: \(degraded)")
  }
}
