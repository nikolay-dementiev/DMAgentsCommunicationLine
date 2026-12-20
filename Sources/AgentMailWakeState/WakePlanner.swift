import Foundation

/// One tick of the decision: every agent is decided on its own, then what is ripe becomes at most
/// one notification, and only if the hourly limit has room.
public enum WakePlanner {
  public static func plan(
    rows: [AgentRow], state: WakeState, now: Date, detail: NotificationDetail, wording: Wording,
    failing: Set<String> = [], failuresSilenced: Bool = false, pausedAll: Bool = false,
    frozen: Set<String> = []
  ) -> (WakeNotice?, WakeState) {
    let slept = state.lastTick.map { now.timeIntervalSince($0) >= WakeLimits.sleepGap } ?? false
    var next = WakeState()
    next.lastTick = now
    // A time after now means the clock went back: it must not hold the limit for hours.
    next.notificationTimes = state.notificationTimes.filter {
      $0 <= now && now.timeIntervalSince($0) < 3600
    }
    var ripe: [(row: AgentRow, action: WakeAction)] = []
    next.notifier = state.notifier
    for row in rows {
      // A dual agent with one failing source is frozen as a whole: half of its picture is old.
      if frozen.contains(row.key), let kept = state.agents[row.key] {
        next.agents[row.key] = kept
        continue
      }
      let before = state.agents[row.key] ?? AgentState()
      let (action, after) = WakeDecision.decide(
        row.observation, state: before, now: now, slept: slept)
      next.agents[row.key] = after
      next.agents[row.key]?.pending = row.observation.pending
      if action != .none { ripe.append((row, action)) }
    }
    // An agent whose source failed is not decided: it keeps what it was told, so that the same
    // mail is not news when the source answers again.
    for key in frozen where next.agents[key] == nil {
      if let kept = state.agents[key] { next.agents[key] = kept }
    }
    next.pausedAllSince = pausedAll ? min(state.pausedAllSince ?? now, now) : nil
    for source in failing {
      var failure = state.failures[source] ?? SourceFailure(since: now)
      if failure.since > now { failure.since = now }
      next.failures[source] = failure
    }
    guard !ripe.isEmpty else {
      let notice =
        failureNotice(into: &next, now: now, silenced: failuresSilenced)
        ?? pauseNotice(into: &next, now: now)
      return (notice, next)
    }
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

  /// One fixed text for every source that has been failing for an hour and was not told yet. It
  /// counts toward the hourly limit and names nothing: the person runs `mail-wake status`.
  private static func failureNotice(
    into next: inout WakeState, now: Date, silenced: Bool
  ) -> WakeNotice? {
    guard !silenced, next.notificationTimes.count < WakeLimits.notificationsPerHour else {
      return nil
    }
    let ripe = next.failures.filter {
      !$0.value.told && now.timeIntervalSince($0.value.since) >= WakeLimits.failureNotice
    }
    guard !ripe.isEmpty else { return nil }
    for source in ripe.keys { next.failures[source]?.told = true }
    next.notificationTimes.append(now)
    return WakeNotice(
      title: "Mail notifications are not working",
      body: "A mail source has failed for an hour. In a terminal, run: mail-wake status",
      keys: [])
  }

  /// Pausing everything is the everyday switch; a week of it is worth one line, and the same
  /// line again each week, so that it is not forgotten.
  private static func pauseNotice(into next: inout WakeState, now: Date) -> WakeNotice? {
    guard let since = next.pausedAllSince,
      now.timeIntervalSince(since) >= WakeLimits.pauseNotice,
      next.notificationTimes.count < WakeLimits.notificationsPerHour
    else { return nil }
    next.pausedAllSince = now
    next.notificationTimes.append(now)
    return WakeNotice(
      title: "Mail notifications are paused",
      body: "They have been paused for a week. In a terminal, run: mail-wake status",
      keys: [])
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
