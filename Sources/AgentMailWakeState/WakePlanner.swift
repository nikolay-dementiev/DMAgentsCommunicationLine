import Foundation

/// One tick of the decision: every agent is decided on its own, then what is ripe becomes at most
/// one notification, and only if the hourly limit has room.
public enum WakePlanner {
  public static func plan(
    rows: [AgentRow], state: WakeState, now: Date, detail: NotificationDetail, wording: Wording
  ) -> (WakeNotice?, WakeState) {
    let slept = state.lastTick.map { now.timeIntervalSince($0) >= WakeLimits.sleepGap } ?? false
    var next = WakeState()
    next.lastTick = now
    // A time after now means the clock went back: it must not hold the limit for hours.
    next.notificationTimes = state.notificationTimes.filter {
      $0 <= now && now.timeIntervalSince($0) < 3600
    }
    var ripe: [(row: AgentRow, action: WakeAction)] = []
    for row in rows {
      let before = state.agents[row.key] ?? AgentState()
      let (action, after) = WakeDecision.decide(
        row.observation, state: before, now: now, slept: slept)
      next.agents[row.key] = after
      if action != .none { ripe.append((row, action)) }
    }
    guard !ripe.isEmpty else { return (nil, next) }
    guard next.notificationTimes.count < WakeLimits.notificationsPerHour else {
      // Nobody is marked told: the mail waits for the next tick that has room.
      for entry in ripe {
        let before = state.agents[entry.row.key] ?? AgentState()
        next.agents[entry.row.key]?.told = before.told
        next.agents[entry.row.key]?.reminders = before.reminders
        next.agents[entry.row.key]?.noticed = before.noticed
        next.agents[entry.row.key]?.risenAt = before.risenAt
      }
      next.heldBack = ripe.count
      return (nil, next)
    }
    next.notificationTimes.append(now)
    return (notification(ripe, detail: detail, wording: wording, held: state.heldBack), next)
  }

  private static func notification(
    _ ripe: [(row: AgentRow, action: WakeAction)], detail: NotificationDetail, wording: Wording,
    held: Int
  ) -> WakeNotice {
    let rows = ripe.map(\.row)
    let reminder = ripe.allSatisfy { $0.action == .remind }
    let suffix = wording.held(held)
    var title: String
    var body: String
    switch (detail, rows.count) {
    case (.minimal, _):
      (title, body) = wording.minimal(count: rows.count)
    case (.names, 1):
      title = wording.title(for: rows[0], reminder: reminder)
      body = wording.body(for: rows[0])
    case (.names, _):
      title = wording.mergedTitle(count: rows.count, reminder: reminder)
      body = wording.mergedBody(rows: rows)
    }
    body = Display.safe(body + suffix, limit: Display.bodyLimit)
    title = Display.safe(title, limit: Display.titleLimit)
    return WakeNotice(title: title, body: body, keys: rows.map(\.key).sorted())
  }
}
