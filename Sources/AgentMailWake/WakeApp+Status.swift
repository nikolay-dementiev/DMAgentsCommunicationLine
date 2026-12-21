import AgentMailAdapters
import AgentMailHook
import AgentMailKit
import AgentMailNotifierExchange
import AgentMailWakeState
import Foundation

extension WakeApp {
  func status(json: Bool) -> KitResult {
    let paths = dependencies.paths
    let now = dependencies.now()
    var unreadable: [String] = []
    var held = false
    do {
      held = try FlockWaiterLock(path: paths.lock).isHeld()
    } catch {
      unreadable.append("the lock file \(paths.lock) cannot be read")
    }
    let beat = HeartbeatFile(path: paths.heartbeat).state(now: now)
    if beat == .unreadable {
      unreadable.append("the heartbeat file \(paths.heartbeat) cannot be read")
    }
    let loaded = WakeStateStore(path: paths.state).load()
    let state = loaded.state
    if loaded.note != nil {
      unreadable.append("the state file \(paths.state) cannot be read and was reset")
    }
    let missing = settingsReasons()
    var settings = NotificationSettings()
    var settingsNote: String?
    do {
      if let config = try WakeConfigStore(path: paths.wakeConfig).load() {
        try config.requireReadableNotifications()
        settings = config.notifications
      }
    } catch {
      settingsNote = "wake.json or its notifications field cannot be read: \(error)"
    }
    var running: String
    var unknown = false
    switch (beat, held) {
    case (.fresh, _): running = "running"
    case (_, true): running = "running, but it has not looked at mail for a while"
    default:
      // A file that cannot be read proves nothing: it is not said that the program is stopped.
      unknown = !unreadable.isEmpty
      running =
        unknown
        ? "unknown: a file it keeps cannot be read (see the problem lines)"
        : "not running; start it with: commline mail-wake enable"
    }
    // Running and watching nobody is not running: the first line says so.
    if beat == .fresh, state.lastTick != nil, state.watch.agents == 0 {
      running = "running, but it watches no agent"
    }
    if json {
      return Self.document(
        running: unknown
          ? nil
          : (beat == .fresh || held)
            && !(beat == .fresh && state.lastTick != nil && state.watch.agents == 0),
        heartbeat: beat, state: state, settings: settings,
        note: settingsNote, reasons: missing + state.watch.reasons, unreadable: unreadable,
        permission: readPermission())
    }
    var lines = ["mail-wake: \(running)"]
    if let last = state.lastTick {
      lines.append("last look at mail: \(Self.stamp(last))")
      let watch = state.watch
      lines.append(
        "watching \(watch.agents) agents: commline \(watch.commline), files \(watch.file)")
      for (family, count) in watch.families.sorted(by: { $0.key < $1.key }) {
        lines.append("  family \(family): \(count)")
      }
    }
    for reason in missing + state.watch.reasons { lines.append("not watched: \(reason)") }
    for problem in state.watch.problems { lines.append("problem: \(problem)") }
    for text in unreadable { lines.append("problem: \(text)") }
    if let failure = state.notifier {
      lines.append(
        "problem: the last notification could not be shown (\(failure.category)) at \(Self.stamp(failure.at))"
      )
    }
    for (source, failure) in state.failures.sorted(by: { $0.key < $1.key }) {
      lines.append("failing since \(Self.stamp(failure.since)): \(source)")
    }
    lines.append(permissionLine())
    lines += Self.pauseLines(settings.pruned(now: now))
    lines.append("notifications say: \(settings.detail.rawValue)")
    if let settingsNote { lines.append(settingsNote) }
    return Self.say(lines.joined(separator: "\n") + "\n", .done)
  }

  /// The JSON form leaves it out when it cannot be read; the text form says why.
  private func readPermission() -> NotificationPermission? {
    do { return try dependencies.permission() } catch { return nil }
  }

  private func permissionLine() -> String {
    let read: NotificationPermission?
    do { read = try dependencies.permission() } catch {
      return "notifications: what macOS allows cannot be read (\(error))"
    }
    let place = "System Settings, Notifications, commline"
    let notAsked = "notifications: not asked yet: run `commline mail-wake enable`"
    guard let read else { return notAsked }
    let words: String
    switch (read.authorization, read.shows) {
    case (.notDetermined, _): words = notAsked
    case (.denied, _): words = "notifications: refused: \(place)"
    case (_, true): words = "notifications: allowed"
    default:
      words =
        "notifications: allowed, but nothing is shown on screen: \(place), "
        + "choose Banners or Alerts"
    }
    let at = Date(timeIntervalSince1970: Double(read.readAtMs) / 1000)
    return "\(words) (read \(Self.stamp(at)))"
  }

  /// Why nobody may be watched: the settings file of the mail programs is missing or unreadable,
  /// or a family has no observer token.
  private func settingsReasons() -> [String] {
    let path = "\(dependencies.paths.settingsDir)/\(MasterStore.masterName)"
    do {
      let master = try dependencies.loadMaster()
      let needing = Set(master.agents.values.filter { $0.commline != nil }.map(\.family))
      return needing.sorted().compactMap { name in
        master.families[name]?.observerTokenFile == nil
          ? "family \(name) has no observer_token_file in \(path)" : nil
      }
    } catch {
      if FileManager.default.fileExists(atPath: path) {
        return ["\(path) cannot be read (\(error)): nobody is watched"]
      }
      return [
        "\(path) does not exist: nobody is watched; you write it, see \"The master file\" in docs/agent-mail/kit.md"
      ]
    }
  }

  private static func stamp(_ date: Date) -> String {
    ISO8601DateFormatter().string(from: date)
  }

  private static func until(_ value: NotificationSettings.Until) -> String {
    switch value {
    case .forever: return "forever"
    case .until(let date): return "until \(stamp(date))"
    }
  }

  private static func pauseLines(_ settings: NotificationSettings) -> [String] {
    var lines: [String] = []
    if let all = settings.pausedAll { lines.append("paused, everything: \(until(all))") }
    for (name, value) in settings.pausedFamilies.sorted(by: { $0.key < $1.key }) {
      lines.append("paused, family \(name): \(until(value))")
    }
    for (name, value) in settings.pausedAgents.sorted(by: { $0.key < $1.key }) {
      lines.append("paused, agent \(name): \(until(value))")
    }
    return lines
  }

  private static func document(
    running: Bool?, heartbeat: HeartbeatFile.State, state: WakeState,
    settings: NotificationSettings,
    note: String?, reasons: [String], unreadable: [String], permission: NotificationPermission?
  ) -> KitResult {
    var object: [String: Any] = [
      "version": 1, "running": running as Any? ?? NSNull(), "heartbeat": "\(heartbeat)",
      "detail": settings.detail.rawValue,
      "failing": state.failures.keys.sorted(),
      "watching": [
        "agents": state.watch.agents, "commline": state.watch.commline, "file": state.watch.file,
        "families": state.watch.families,
      ] as [String: Any],
      "not_watched": reasons,
      "problems": state.watch.problems + unreadable,
      "paused": settings.jsonObject()["paused"] ?? [String: Any](),
    ]
    if let last = state.lastTick { object["last_tick_ms"] = Int(last.timeIntervalSince1970 * 1000) }
    if let note { object["settings_error"] = note }
    if let permission {
      object["permission"] =
        [
          "authorization": permission.authorization.rawValue, "style": permission.style.rawValue,
          "previews": permission.previews.rawValue, "read_at_ms": permission.readAtMs,
        ] as [String: Any]
    }
    if let failure = state.notifier {
      object["notifier"] =
        [
          "category": failure.category, "at_ms": Int(failure.at.timeIntervalSince1970 * 1000),
        ] as [String: Any]
    }
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    else { return say("the status could not be encoded\n", .failed) }
    return say(String(decoding: data, as: UTF8.self) + "\n", .done)
  }
}
