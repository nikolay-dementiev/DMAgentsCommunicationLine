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
  private var listSource: (any RowSource)?
  private var fileSource: (any RowSource)?
  private var listRows: [SourceRow] = []
  private var listProblems: [SourceProblem] = []
  private var lastList: Date?
  private var lastRows: [AgentRow] = []
  private var lastLogged: [String: Date] = [:]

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

    var rows = lastRows
    do {
      let loaded = try dependencies.loadMaster()
      if loaded != master {
        master = loaded
        listSource = dependencies.makeListSource(loaded)
        fileSource = dependencies.makeFileSource(loaded)
        lastList = nil
      }
      if lastList.map({ now.timeIntervalSince($0) >= WakeLimits.listInterval || $0 > now }) ?? true,
        let listSource
      {
        let reading = await listSource.read()
        listRows = reading.rows
        listProblems = reading.problems
        lastList = now
      }
      let fileReading = await fileSource?.read() ?? SourceReading()
      report.problems += listProblems + fileReading.problems
      rows = assemble(
        list: listRows, file: fileReading.rows, config: config, settings: settings,
        settingsBroken: settingsBroken, now: now)
      lastRows = rows
      try? dependencies.heartbeat.write(at: now)
    } catch {
      report.problems.append(
        SourceProblem(source: "config", category: "master_unreadable", detail: ""))
    }

    let failing = Set(report.problems.map(\.source))
    let (notice, next) = WakePlanner.plan(
      rows: rows, state: state, now: now, detail: settings.detail,
      wording: Wording(timeZone: dependencies.timeZone), failing: failing,
      failuresSilenced: settings.pausedAll?.covers(now) == true,
      pausedAll: settings.pausedAll?.covers(now) == true)
    state = next
    if let notice {
      report.notice = notice
      let outcome = await dependencies.notifier.show(title: notice.title, body: notice.body)
      report.shown = outcome
      if case .failed(let category) = outcome {
        report.problems.append(SourceProblem(source: "notifier", category: category, detail: ""))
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

  /// A problem that lasts is written once an hour, not once a tick.
  private func logOnce(_ problem: SourceProblem, at now: Date) {
    let key = "\(problem.category) \(problem.source)"
    if let last = lastLogged[key], now.timeIntervalSince(last) < 3600, last <= now { return }
    lastLogged[key] = now
    dependencies.log.record(category: problem.category, source: problem.source, at: now)
  }

  private func assemble(
    list: [SourceRow], file: [SourceRow], config: WakeConfig?, settings: NotificationSettings,
    settingsBroken: Bool, now: Date
  ) -> [AgentRow] {
    var order: [String] = []
    var grouped: [String: [SourceRow]] = [:]
    for row in list + file {
      if grouped[row.key] == nil { order.append(row.key) }
      grouped[row.key, default: []].append(row)
    }
    return order.compactMap { key in
      guard let parts = grouped[key], let first = parts.first else { return nil }
      var pending: [String: Int] = [:]
      for part in parts { pending[part.source] = part.pending }
      let session = parts.first { $0.client != nil }
      let folder = config?.agents.first { binding in
        binding.agent.name == first.name
          && (session?.client == nil || binding.client.rawValue == session?.client)
      }?.folder
      return AgentRow(
        key: key, name: first.name, client: session?.client, folder: folder,
        sessionOpen: session?.sessionOpen ?? false, busySince: session?.busySince,
        observation: AgentObservation(
          pending: pending, delivery: Self.merged(parts.map(\.delivery)),
          paused: settingsBroken || settings.isPaused(key: key, family: first.family, now: now)))
    }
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
