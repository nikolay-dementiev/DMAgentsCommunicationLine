import AgentMailShared
import AgentMailStack
import AgentMailApplication
import AgentMailDomain
import Foundation

/// `mail-status [--family F]`: modes, channel health, unhandled mail, waiters, events and the
/// reconciliation of dual messages, for every agent of the master file.
enum StatusTool {
  static func run(
    _ arguments: [String], environment: [String: String], dependencies: KitDependencies
  ) async throws -> KitResult {
    var options = try KitArguments.parse(
      arguments, environment: environment, valued: ["--family"])
    guard options.positional.count <= 1 else {
      throw KitUsage("mail-status takes one family at most")
    }
    if let word = options.positional.first { options.values["--family"] = word }
    let store = MasterStore(
      directory: options.settingsDir, writer: dependencies.writer, clock: dependencies.clock)
    let master = try store.load().file
    var families = Set(master.agents.values.map(\.family)).union(master.families.keys).sorted()
    if let wanted = options.values["--family"] {
      guard families.contains(wanted) else { throw KitUsage("no family named \(wanted)") }
      families = [wanted]
    }
    let timeout = Duration.seconds(options.channelTimeoutSeconds)
    let wake = WakeView.read(
      settingsDir: options.settingsDir, environment: environment,
      now: Date(timeIntervalSince1970: Double(dependencies.clock.nowMs()) / 1000))
    var rows: [[String: Any]] = []
    var findings: [Finding] = []
    var degraded: [[String: Any]] = []
    for family in families {
      let directory = await principals(
        family: family, master: master, dependencies: dependencies, timeout: timeout,
        degraded: &degraded)
      for agent in master.agents.values.filter({ $0.family == family }).sorted(by: {
        $0.name < $1.name
      }) {
        rows.append(
          await row(
            agent, master: master, directory: directory, dependencies: dependencies,
            timeout: timeout, wake: wake, degraded: &degraded))
      }
      let report = await Reconciler(
        runner: dependencies.runner, timeout: timeout,
        viewDocument: { try dependencies.makeViewDocument($0, $1) }
      )
      .reconcile(master: master, family: family)
      findings += report.findings
      // The row of an agent has said what is wrong with its ledger already.
      let ledgerSaid = Set(
        degraded.compactMap {
          ($0["reason"] as? String)?.hasPrefix("ledger") == true ? $0["agent"] as? String : nil
        })
      degraded += report.degraded
        .filter { !($0.reason.hasPrefix("ledger") && ledgerSaid.contains($0.agent)) }
        .map { ["agent": $0.agent, "channel": NSNull(), "reason": $0.reason] }
    }
    let clean = degraded.isEmpty && findings.isEmpty
    let status: KitExit = clean ? .done : .findings
    if options.json {
      return KitRender.document(
        [
          "agents": rows,
          "findings": findings.map {
            ["kind": $0.kind, "mail_id": $0.mailID, "agent": $0.agent, "detail": $0.detail]
          },
          "degraded": degraded,
        ], status: status)
    }
    return KitResult(
      stdout: text(rows, findings, degraded), stderr: "", status: status.rawValue)
  }

  // MARK: - Collecting

  private static func principals(
    family: String, master: MasterFile, dependencies: KitDependencies, timeout: Duration,
    degraded: inout [[String: Any]]
  ) async -> [PrincipalInfo]? {
    guard let channel = master.agents.values.compactMap(\.commline).first(where: { _ in true }),
      master.agents.values.contains(where: { $0.family == family && $0.commline != nil })
    else { return nil }
    guard let observer = master.families[family]?.observerTokenFile else { return nil }
    let own =
      master.agents.values.first { $0.family == family && $0.commline != nil }?.commline ?? channel
    do {
      return try await dependencies.commlineDirectory(timeout: timeout).principals(
        family: family, channel: own, observerTokenFile: observer)
    } catch {
      degraded.append([
        "agent": NSNull(), "channel": "commline",
        "reason": "principal list for \(family): \(error)",
      ])
      return nil
    }
  }

  private static func row(
    _ agent: MasterFile.Agent, master: MasterFile, directory: [PrincipalInfo]?,
    dependencies: KitDependencies, timeout: Duration, wake: WakeView,
    degraded: inout [[String: Any]]
  ) async -> [String: Any] {
    var channels: [[String: Any]] = []
    let settings: AgentSettings?
    do {
      settings = try AgentSettings.parse(try dependencies.makeViewDocument(master, agent.name))
    } catch {
      degraded.append(
        ["agent": agent.name, "channel": NSNull(), "reason": "settings: \(error)"])
      settings = nil
    }
    if let settings {
      let complaints = Complaints()
      let stack = ChannelSetBuilder(
        runner: dependencies.runner, timeout: timeout, complain: { complaints.add($0) }
      )
      .build(settings: settings, events: NoEvents(), routeOverride: nil)
      let report = await stack.set.peek()
      // What belongs to the agent and to no channel: its ledger.
      for part in report.degraded where part.channel == nil {
        degraded.append(["agent": agent.name, "channel": NSNull(), "reason": part.reason])
      }
      for id in ChannelID.allCases where settings.configuredChannels.contains(id) {
        let failure = report.degraded.first { $0.channel == id }?.reason
        let unreachable = report.unreachable && failure == nil
        let problem = failure ?? (unreachable ? "the channel did not answer" : nil)
        if let problem {
          degraded.append(
            ["agent": agent.name, "channel": id.rawValue, "reason": problem + complaints.suffix])
        }
        channels.append([
          "id": id.rawValue, "health": problem == nil ? "ok" : "degraded",
          "detail": problem ?? NSNull(),
          "unhandled": report.items.filter { $0.channels.contains(id) }.count,
        ])
      }
    }
    var running = false
    do {
      running = try FlockWaiterLock(path: "\(agent.stateDir)/waiter.lock").isHeld()
    } catch {
      degraded.append([
        "agent": agent.name, "channel": NSNull(),
        "reason": "waiter lock cannot be tested: \(error)",
      ])
    }
    let principal = directory?.first { $0.id == agent.commline?.principalID }
    let commline: Any =
      principal.map {
        [
          "pending": $0.pending, "enabled": $0.enabled,
          "listening_since_ms": $0.listeningSinceMs ?? NSNull(),
        ] as [String: Any]
      } ?? NSNull()
    let eventsInfo = events(
      agent, now: Int(dependencies.clock.nowMs()), degraded: &degraded)
    return [
      "name": agent.name, "family": agent.family, "mode": agent.mode.rawValue,
      "facade": facade(agent.facade), "channels": channels, "waiter": ["running": running],
      "commline": commline, "events": eventsInfo,
      "reach": wake.reach(of: agent, principal: principal, waiterParked: running, master: master),
      "start": await start(agent, dependencies: dependencies, timeout: timeout),
    ]
  }

  /// Whether a session of the agent is about to be woken; null without a commline channel.
  private static func start(
    _ agent: MasterFile.Agent, dependencies: KitDependencies, timeout: Duration
  ) async -> Any {
    guard let channel = agent.commline else { return NSNull() }
    let found: StartStates.Agent
    do {
      found = try await dependencies.commlineDirectory(timeout: timeout)
        .startStates(channel: channel).of(channel.principalID)
    } catch {
      let code = (error as? KitFailure)?.code ?? "commline_failed"
      found = StartStates.Agent(state: "unknown", reason: "commline cannot say: \(code)")
    }
    return ["state": found.state, "reason": found.reason ?? NSNull()] as [String: Any]
  }

  private static func facade(_ marker: MasterFile.Facade?) -> [String: Any] {
    let state =
      marker?.verifiedMs != nil ? "verified" : (marker?.referenceMs != nil ? "marking" : "none")
    return [
      "state": state, "reference_ms": marker?.referenceMs ?? NSNull(),
      "verified_ms": marker?.verifiedMs ?? NSNull(),
    ]
  }

  private static func events(
    _ agent: MasterFile.Agent, now: Int, degraded: inout [[String: Any]]
  ) -> [String: Any] {
    var recent: [String: Int] = [:]
    var lastWake: Int?
    var lastFallback: Int?
    let eventsPath = "\(agent.stateDir)/events.jsonl"
    var text: String?
    func report(_ reason: String) {
      degraded.append(["agent": agent.name, "channel": NSNull(), "reason": "events: \(reason)"])
    }
    do {
      if try NoFollow.exists(eventsPath) { text = try NoFollow.readString(eventsPath) }
    } catch {
      report("\(eventsPath): \(error)")
    }
    var badTimes = 0
    if let text {
      for line in text.split(separator: "\n") {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)),
          let event = object as? [String: Any], let kind = event["kind"] as? String,
          let time = event["at_ms"]
        else { continue }
        // A time before the epoch, or one that is no number, cannot be compared with now.
        guard let at = time as? Int, at >= 0 else {
          badTimes += 1
          continue
        }
        if now - at <= 3_600_000 { recent[kind, default: 0] += 1 }
        if kind == "wake_channel_failure" { lastWake = max(lastWake ?? at, at) }
        if kind == "settings_fallback" { lastFallback = max(lastFallback ?? at, at) }
      }
    }
    if badTimes > 0 { report("\(badTimes) events with an impossible time") }
    return [
      "last_hour": recent, "last_wake_channel_failure_ms": lastWake ?? NSNull(),
      "last_settings_fallback_ms": lastFallback ?? NSNull(),
    ]
  }

  // MARK: - Text

  private static func text(
    _ rows: [[String: Any]], _ findings: [Finding], _ degraded: [[String: Any]]
  ) -> String {
    var out = ""
    for row in rows {
      let facade = (row["facade"] as? [String: Any])?["state"] as? String ?? "none"
      out +=
        "\(row["name"] ?? "") (\(row["family"] ?? "")): \(row["mode"] ?? "") facade=\(facade)\n"
      for channel in row["channels"] as? [[String: Any]] ?? [] {
        let unhandled = (channel["unhandled"] as? Int).map(String.init) ?? "?"
        out += "  \(channel["id"] ?? ""): \(channel["health"] ?? "") unhandled \(unhandled)"
        if let detail = channel["detail"] as? String { out += " (\(detail))" }
        out += "\n"
      }
      let waiter = (row["waiter"] as? [String: Any])?["running"] as? Bool == true
      out += "  waiter \(waiter ? "running" : "not running")\n"
      let reach = row["reach"] as? [String: Any]
      out += "  reach \(reach?["state"] as? String ?? "none")"
      if let reason = reach?["reason"] as? String { out += " (\(reason))" }
      out += "\n"
      if let start = row["start"] as? [String: Any] {
        out += "  start \(start["state"] as? String ?? "unknown")"
        if let reason = start["reason"] as? String { out += " (\(reason))" }
        out += "\n"
      }
    }
    for finding in findings {
      out += "FINDING \(finding.kind) \(finding.mailID) agent \(finding.agent): \(finding.detail)\n"
    }
    for entry in degraded where entry["agent"] is NSNull || entry["channel"] is NSNull {
      out += "DEGRADED \(entry["agent"] as? String ?? "-"): \(entry["reason"] ?? "")\n"
    }
    return out
  }
}
