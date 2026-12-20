import AgentMailHook
import AgentMailWakeState
import Foundation

/// What `mail-status` knows of `mail-wake`: whether it is alive and who is paused. Anything it
/// cannot read counts against a notification, never for one.
struct WakeView {
  let heartbeatFresh: Bool
  let settings: NotificationSettings
  /// `wake.json` cannot be read, so `mail-wake` pauses every agent: nothing is promised.
  var settingsUnreadable = false
  let now: Date

  static func read(settingsDir: String, environment: [String: String], now: Date) -> WakeView {
    var fresh = false
    if let home = environment["HOME"], !home.isEmpty {
      fresh = HeartbeatFile(path: WakePaths(home: home).heartbeat).state(now: now) == .fresh
    }
    var settings = NotificationSettings()
    var unreadable = false
    do {
      if let config = try WakeConfigStore(path: "\(settingsDir)/wake.json").load() {
        try config.requireReadableNotifications()
        settings = config.notifications
      }
    } catch {
      unreadable = true
    }
    return WakeView(
      heartbeatFresh: fresh, settings: settings, settingsUnreadable: unreadable, now: now)
  }

  func reach(
    of agent: MasterFile.Agent, principal: PrincipalInfo?, waiterParked: Bool, master: MasterFile
  ) -> [String: Any] {
    let key = agent.commline?.principalID ?? "\(agent.family)/\(agent.name)"
    // A retired family gave up its file mailbox and lives on commline alone: it is watched.
    let watched = master.families[agent.family] != nil
    let seenByList = principal?.enabled == true
    let seenByFiles = agent.file != nil && agent.mode != .commline
    let composed = ComposedReach.compose(
      service: principal.flatMap { ServiceReach(rawValue: $0.reach) },
      waiterParked: waiterParked, heartbeatFresh: heartbeatFresh,
      paused: settingsUnreadable
        || settings.isPaused(key: key, family: agent.family, now: now),
      seen: watched && (seenByList || seenByFiles))
    return ["state": composed.state.rawValue, "reason": composed.reason ?? NSNull()]
  }
}
