import AgentMailAdapters
import AgentMailHook
import AgentMailKit
import AgentMailWakeState
import Foundation

extension WakeApp {
  func status(json: Bool) -> KitResult {
    let paths = dependencies.paths
    let now = dependencies.now()
    let held = (try? FlockWaiterLock(path: paths.lock).isHeld()) ?? false
    let beat = HeartbeatFile(path: paths.heartbeat).state(now: now)
    let state = WakeStateStore(path: paths.state).load().state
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
    switch (beat, held) {
    case (.fresh, _): running = "running"
    case (_, true): running = "running, but it has not looked at mail for a while"
    default: running = "not running; start it with: commline mail-wake enable"
    }
    // Running and watching nobody is not running: the first line says so.
    if beat == .fresh, state.lastTick != nil, state.watch.agents == 0 {
      running = "running, but it watches no agent"
    }
    if json {
      return Self.document(
        running: (beat == .fresh || held)
          && !(beat == .fresh && state.lastTick != nil && state.watch.agents == 0),
        heartbeat: beat, state: state, settings: settings,
        note: settingsNote)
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
      for reason in watch.reasons { lines.append("not watched: \(reason)") }
    }
    for (source, failure) in state.failures.sorted(by: { $0.key < $1.key }) {
      lines.append("failing since \(Self.stamp(failure.since)): \(source)")
    }
    lines += Self.pauseLines(settings.pruned(now: now))
    lines.append("notifications say: \(settings.detail.rawValue)")
    if let settingsNote { lines.append(settingsNote) }
    return Self.say(lines.joined(separator: "\n") + "\n", .done)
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
    running: Bool, heartbeat: HeartbeatFile.State, state: WakeState, settings: NotificationSettings,
    note: String?
  ) -> KitResult {
    var object: [String: Any] = [
      "version": 1, "running": running, "heartbeat": "\(heartbeat)",
      "detail": settings.detail.rawValue,
      "failing": state.failures.keys.sorted(),
      "watching": [
        "agents": state.watch.agents, "commline": state.watch.commline, "file": state.watch.file,
        "families": state.watch.families,
      ] as [String: Any],
      "not_watched": state.watch.reasons,
      "paused": settings.jsonObject()["paused"] ?? [String: Any](),
    ]
    if let last = state.lastTick { object["last_tick_ms"] = Int(last.timeIntervalSince1970 * 1000) }
    if let note { object["settings_error"] = note }
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    else { return say("the status could not be encoded\n", .failed) }
    return say(String(decoding: data, as: UTF8.self) + "\n", .done)
  }
}
