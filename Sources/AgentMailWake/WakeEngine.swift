import AgentMailHook
import AgentMailKit
import AgentMailWakeState
import Foundation

/// What the engine needs from the machine. Every member can be replaced by a test.
public struct WakeDependencies: Sendable {
  public var loadMaster: @Sendable () throws -> MasterFile
  public var loadConfig: @Sendable () throws -> WakeConfig?
  public var makeListSource: @Sendable (MasterFile) -> any RowSource
  public var makeFileSource: @Sendable (MasterFile) -> any RowSource
  public var notifier: any Notifier
  public var stateStore: WakeStateStore
  public var heartbeat: HeartbeatFile
  public var log: WakeLog
  public var timeZone: TimeZone

  public init(
    loadMaster: @escaping @Sendable () throws -> MasterFile,
    loadConfig: @escaping @Sendable () throws -> WakeConfig?,
    makeListSource: @escaping @Sendable (MasterFile) -> any RowSource,
    makeFileSource: @escaping @Sendable (MasterFile) -> any RowSource,
    notifier: any Notifier, stateStore: WakeStateStore, heartbeat: HeartbeatFile, log: WakeLog,
    timeZone: TimeZone = .current
  ) {
    self.loadMaster = loadMaster
    self.loadConfig = loadConfig
    self.makeListSource = makeListSource
    self.makeFileSource = makeFileSource
    self.notifier = notifier
    self.stateStore = stateStore
    self.heartbeat = heartbeat
    self.log = log
    self.timeZone = timeZone
  }
}

public struct TickReport: Equatable, Sendable {
  public var problems: [SourceProblem] = []
  public var notice: WakeNotice?
  public var shown: NotifyOutcome?
}

/// One tick of `mail-wake`: read the sources, decide, notify, remember. It keeps no clock and
/// never sleeps; the run loop owns time.
public actor WakeEngine {
  private let dependencies: WakeDependencies
  private var state: WakeState
  private var master: MasterFile?
  private var identities: [String: (name: String, family: String)] = [:]
  private var listSource: (any RowSource)?
  private var fileSource: (any RowSource)?
  private var listRows: [SourceRow] = []
  private var listProblems: [SourceProblem] = []
  private var listNotes: [String] = []
  private var fileRows: [SourceRow] = []
  private var fileProblems: [SourceProblem] = []
  private var lastList: Date?
  private var lastRows: [AgentRow] = []
  private var lastLogged: [String: Date] = [:]
  /// Agents with a count carried over from an earlier tick because one of their sources failed.
  private var carriedKeys: Set<String> = []

  public init(_ dependencies: WakeDependencies) {
    self.dependencies = dependencies
    let loaded = dependencies.stateStore.load()
    state = loaded.state
    if let note = loaded.note { dependencies.log.record(category: note, source: "state", at: .now) }
  }

  public func tick(now: Date) async -> TickReport {
    var report = TickReport()
    var settings = NotificationSettings()
    var settingsBroken = false
    var config: WakeConfig?
    do {
      config = try dependencies.loadConfig()
      if let config {
        do {
          try config.requireReadableNotifications()
          settings = config.notifications.pruned(now: now)
        } catch {
          settingsBroken = true
          report.problems.append(
            SourceProblem(source: "config", category: "notifications_unreadable", detail: ""))
        }
      }
    } catch {
      settingsBroken = true
      report.problems.append(
        SourceProblem(source: "config", category: "wake_json_unreadable", detail: ""))
    }

    let before = state
    var rows = lastRows
    var masterFailed = false
    do {
      let loaded = try dependencies.loadMaster()
      if loaded != master {
        master = loaded
        listSource = dependencies.makeListSource(loaded)
        fileSource = dependencies.makeFileSource(loaded)
        lastList = nil
      }
      if lastList.map({ now.timeIntervalSince($0) >= WakeLimits.listInterval || $0 > now }) ?? true
      {
        await readList(at: now)
      }
      let fileReading = await fileSource?.read() ?? SourceReading()
      fileProblems = fileReading.problems
      fileRows = fileReading.rows
      rows = assemble(config: config, settings: settings, settingsBroken: settingsBroken, now: now)
      lastRows = rows
      do {
        try dependencies.heartbeat.write(at: now)
      } catch {
        report.problems.append(
          SourceProblem(source: "heartbeat", category: "heartbeat_not_written", detail: ""))
      }
    } catch {
      // Without the master nothing is known of who is watched: time passes for nobody.
      masterFailed = true
      rows = []
      report.problems.append(
        SourceProblem(source: "config", category: "master_unreadable", detail: ""))
    }
    report.problems += listProblems + fileProblems
    let paused = settings.pausedAll?.covers(now) == true
    func plan(_ rows: [AgentRow]) -> (WakeNotice?, WakeState) {
      WakePlanner.plan(
        rows: rows, state: before, now: now, detail: settings.detail,
        wording: Wording(timeZone: dependencies.timeZone),
        failing: Set(report.problems.map(\.source)), failuresSilenced: paused, pausedAll: paused,
        // Unreadable settings decide nothing: what was told stays told until they can be read.
        frozen: masterFailed || settingsBroken ? Set(before.agents.keys) : frozenKeys(rows: rows))
    }
    var (notice, next) = plan(rows)
    if notice != nil, let lastList, lastList != now, master != nil {
      // The listing may be a minute old: an agent that has just handled its mail is not told.
      await readList(at: now)
      rows = assemble(config: config, settings: settings, settingsBroken: settingsBroken, now: now)
      lastRows = rows
      (notice, next) = plan(rows)
    }
    next.watch = summary(rows: rows)
    state = next
    if let notice {
      report.notice = notice
      if let held = before.notifier, holds(held, at: now) {
        // The program is not started again at every tick.
        state = WakePlanner.unshown(next, before: before, notice: notice)
      } else {
        let outcome = await dependencies.notifier.show(notice)
        report.shown = outcome
        if case .failed(let category) = outcome {
          report.problems.append(SourceProblem(source: "notifier", category: category, detail: ""))
          state = WakePlanner.unshown(next, before: before, notice: notice)
          let earlier = before.notifier.flatMap { $0.category == category ? $0.times ?? 1 : nil }
          state.notifier = NotifierFailure(category: category, at: now, times: (earlier ?? 0) + 1)
        } else {
          state.notifier = nil
        }
      }
    }
    for problem in report.problems { logOnce(problem, at: now) }
    do {
      try dependencies.stateStore.save(state)
    } catch {
      dependencies.log.record(category: "state_not_saved", source: "state", at: now)
    }
    return report
  }

  /// Whether the last failure still stands. A refusal that only the person can lift stands for an
  /// hour, or until the system is seen to allow notifications. Any other failure is tried again at
  /// the next tick and then every quarter of an hour: a post can reach the screen and still be
  /// reported as failed.
  private func holds(_ failure: NotifierFailure, at now: Date) -> Bool {
    let needsThePerson = [
      "permission_not_asked", "permission_denied", "style_none", "quiet_only", "not_installed",
    ]
    let age = now.timeIntervalSince(failure.at)
    guard age >= 0 else { return false }
    if needsThePerson.contains(failure.category) {
      return age < 3600 && !dependencies.notifier.allowedSince(failure.at)
    }
    return (failure.times ?? 1) >= 2 && age < 900
  }

  /// A problem that lasts is written once an hour, not once a tick.
  private func logOnce(_ problem: SourceProblem, at now: Date) {
    let key = "\(problem.category) \(problem.source)"
    if let last = lastLogged[key], now.timeIntervalSince(last) < 3600, last <= now { return }
    lastLogged[key] = now
    dependencies.log.record(category: problem.category, source: problem.source, at: now)
  }

  private func readList(at now: Date) async {
    guard let listSource else { return }
    let reading = await listSource.read()
    listRows = reading.rows
    listProblems = reading.problems
    listNotes = reading.notes
    lastList = now
  }

  private func assemble(
    config: WakeConfig?, settings: NotificationSettings, settingsBroken: Bool, now: Date
  ) -> [AgentRow] {
    carriedKeys = []
    var order: [String] = []
    var grouped: [String: [SourceRow]] = [:]
    for row in listRows + fileRows {
      if grouped[row.key] == nil { order.append(row.key) }
      grouped[row.key, default: []].append(row)
    }
    return order.compactMap { key in
      guard let parts = grouped[key], let first = parts.first else { return nil }
      identities[key] = (first.name, first.family)
      var pending: [String: Int] = [:]
      for part in parts { pending[part.source] = part.pending }
      // A count that could not be read is not zero: the last one stands.
      for (kind, count) in state.agents[key]?.pending ?? [:]
      where pending[kind] == nil && isSick(key: key, kind: kind) {
        pending[kind] = count
        // Half of what is known is old: the agent is not decided on it either way.
        carriedKeys.insert(key)
      }
      let session = parts.first { $0.client != nil }
      let folder = config?.agents.first { binding in
        binding.agent.name == first.name
          && (session?.client == nil || binding.client.rawValue == session?.client)
      }?.folder
      return AgentRow(
        key: key, name: first.name, family: first.family, client: session?.client, folder: folder,
        sessionOpen: session?.sessionOpen ?? false, busySince: session?.busySince,
        observation: AgentObservation(
          pending: pending, delivery: Self.merged(parts.map(\.delivery)),
          paused: settingsBroken || settings.isPaused(key: key, family: first.family, now: now),
          sessionEnded: session.map { !$0.sessionOpen } ?? false,
          starting: parts.contains(where: \.starting)))
    }
  }

  /// Agents of a failing source that gave no row: they are left as they are.
  private func frozenKeys(rows: [AgentRow]) -> Set<String> {
    let present = Set(rows.map(\.key))
    var frozen = carriedKeys
    for (key, agent) in state.agents where !present.contains(key) {
      let kinds = Set(agent.pending.keys)
      if !kinds.isEmpty, kinds.allSatisfy({ isSick(key: key, kind: $0) }) { frozen.insert(key) }
    }
    return frozen
  }

  /// A count is kept only when the settings still give the agent that channel and the failing
  /// source is the one that serves it: its own mailbox, or the store of its family. A broken
  /// source of somebody else never silences an agent that does not use it. An agent whose
  /// identity is not known yet (after a restart, without a row) falls back to the kind of count.
  private func isSick(key: String, kind: String) -> Bool {
    let configured = master?.agents.values.first {
      ($0.commline?.principalID ?? "\($0.family)/\($0.name)") == key
    }
    guard let identity = configured.map({ ($0.name, $0.family) }) ?? identities[key] else {
      return kind == "file" ? !fileProblems.isEmpty : !listProblems.isEmpty
    }
    let (name, family) = identity
    switch kind {
    case "file":
      if let configured, configured.file == nil || configured.mode == .commline { return false }
      return fileProblems.contains { $0.source == "file:\(family)/\(name)" }
    case "commline":
      if let configured, configured.commline == nil { return false }
      let own = "commline:"
      return listProblems.contains { problem in
        // A missing observer token is a setting, not a failure: that channel is not watched, and a
        // dual agent keeps its mailbox watched.
        guard problem.source.hasPrefix(own),
          !["observer_token_conflict", "rows_truncated", "no_observer_token"].contains(
            problem.category)
        else { return false }
        return problem.source.dropFirst(own.count).split(separator: ",").map(String.init)
          .contains(family)
      }
    default:
      return false
    }
  }

  private func summary(rows: [AgentRow]) -> WatchSummary {
    var watch = WatchSummary()
    watch.agents = rows.count
    for row in rows {
      if row.observation.pending["commline"] != nil { watch.commline += 1 }
      if row.observation.pending["file"] != nil { watch.file += 1 }
    }
    var seen: Set<String> = []
    for source in listRows + fileRows where seen.insert("\(source.key)").inserted {
      watch.families[source.family, default: 0] += 1
    }
    for family in (master?.families.keys ?? [:].keys).sorted() where watch.families[family] == nil {
      watch.reasons.append("family \(family): no agent is watched")
    }
    watch.reasons += listNotes
    for problem in listProblems + fileProblems {
      watch.problems.append("\(problem.category) \(problem.source)")
    }
    return watch
  }

  /// A parked waiter beats a hooked turn, which beats nothing.
  private static func merged(_ all: [Delivery]) -> Delivery {
    if all.contains(.wakes) { return .wakes }
    var latest: Date?
    for case .turnEnd(let reported) in all where latest.map({ reported > $0 }) ?? true {
      latest = reported
    }
    return latest.map { .turnEnd(reportedAt: $0) } ?? .nothing
  }
}
