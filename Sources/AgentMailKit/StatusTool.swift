import AgentMailAdapters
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
            timeout: timeout, degraded: &degraded))
      }
      let report = await Reconciler(
        runner: dependencies.runner, timeout: timeout,
        viewDocument: { try dependencies.makeViewDocument($0, $1) }
      )
      .reconcile(master: master, family: family)
      findings += report.findings
      degraded += report.degraded.map {
        ["agent": $0.agent, "channel": NSNull(), "reason": $0.reason]
      }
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
    dependencies: KitDependencies, timeout: Duration, degraded: inout [[String: Any]]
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
      let complaints = StatusComplaints()
      let stack = ChannelSetBuilder(
        runner: dependencies.runner, timeout: timeout, complain: { complaints.add($0) }
      )
      .build(settings: settings, events: NoEvents(), routeOverride: nil)
      var report: InboxReport?
      var inboxFailure: String?
      do {
        report = try await stack.set.inbox()
      } catch {
        inboxFailure = "inbox: \(error)"
      }
      for id in ChannelID.allCases where settings.configuredChannels.contains(id) {
        let failure = report?.degraded.first { $0.channel == id }?.reason
        let unreachable = report == nil || (report?.unreachable == true && failure == nil)
        let problem = failure ?? inboxFailure ?? (unreachable ? "the channel did not answer" : nil)
        if let problem {
          degraded.append(
            ["agent": agent.name, "channel": id.rawValue, "reason": problem + complaints.suffix])
        }
        channels.append([
          "id": id.rawValue, "health": problem == nil ? "ok" : "degraded",
          "detail": problem ?? NSNull(),
          "unhandled": report?.items.filter { $0.channels.contains(id) }.count ?? NSNull(),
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
    return [
      "name": agent.name, "family": agent.family, "mode": agent.mode.rawValue,
      "facade": facade(agent.facade), "channels": channels, "waiter": ["running": running],
      "commline": commline, "events": events(agent, now: Int(dependencies.clock.nowMs())),
    ]
  }

  private static func facade(_ marker: MasterFile.Facade?) -> [String: Any] {
    let state =
      marker?.verifiedMs != nil ? "verified" : (marker?.referenceMs != nil ? "marking" : "none")
    return [
      "state": state, "reference_ms": marker?.referenceMs ?? NSNull(),
      "verified_ms": marker?.verifiedMs ?? NSNull(),
    ]
  }

  private static func events(_ agent: MasterFile.Agent, now: Int) -> [String: Any] {
    var recent: [String: Int] = [:]
    var lastWake: Int?
    var lastFallback: Int?
    if let text = try? NoFollow.readString("\(agent.stateDir)/events.jsonl") {
      for line in text.split(separator: "\n") {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)),
          let event = object as? [String: Any], let kind = event["kind"] as? String,
          let at = event["at_ms"] as? Int
        else { continue }
        if now - at <= 3_600_000 { recent[kind, default: 0] += 1 }
        if kind == "wake_channel_failure" { lastWake = max(lastWake ?? at, at) }
        if kind == "settings_fallback" { lastFallback = max(lastFallback ?? at, at) }
      }
    }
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

/// The remarks the channel builders make while a status check runs; they are kept as the cause
/// of a degraded entry instead of being dropped.
private final class StatusComplaints: @unchecked Sendable {
  private let lock = NSLock()
  private var messages: [String] = []

  func add(_ message: String) { lock.withLock { messages.append(message) } }

  var suffix: String {
    let all = lock.withLock { messages }
    return all.isEmpty ? "" : " (" + all.joined(separator: "; ") + ")"
  }
}
