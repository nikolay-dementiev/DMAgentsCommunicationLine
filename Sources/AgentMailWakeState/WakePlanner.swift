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
    var notice = notification(ripe, detail: detail, wording: wording, held: state.heldBack)
    notice.waiting = waiting(rows, next)
    return (notice, next)
  }

  private static func waiting(_ rows: [AgentRow], _ state: WakeState) -> [WaitingRow] {
    rows.compactMap { row in
      guard row.observation.total > 0, let since = state.agents[row.key]?.epochStart else {
        return nil
      }
      return WaitingRow(
        name: Display.safe(row.name), family: Display.safe(row.family),
        count: row.observation.total, since: since)
    }
    .sorted { ($0.since, $0.name) < ($1.since, $1.name) }
  }

  /// `planned` as it must be kept when `notice` reached nobody: its agents are not marked told and
  /// it takes no place in the hourly limit, so that they are told once notifications work.
  public static func unshown(
    _ planned: WakeState, before: WakeState, notice: WakeNotice
  ) -> WakeState {
    var state = planned
    state.heldBack = before.heldBack
    state.notificationTimes = Array(planned.notificationTimes.dropLast())
    for key in notice.keys {
      let old = before.agents[key] ?? AgentState()
      state.agents[key]?.told = old.told
      state.agents[key]?.reminders = old.reminders
      state.agents[key]?.noticed = old.noticed
      state.agents[key]?.risenAt = old.risenAt
    }
    for source in state.failures.keys {
      state.failures[source]?.told = before.failures[source]?.told ?? false
    }
    if state.pausedAllSince != nil {
      state.pausedAllSince = before.pausedAllSince ?? state.pausedAllSince
    }
    return state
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
      countsTitle: "Mail notifications are not working",
      body: "A mail source has failed for an hour. In a terminal, run: mail-wake status",
      keys: [], id: "system")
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
      title: "Mail notifications are paused", countsTitle: "Mail notifications are paused",
      body: "They have been paused for a week. In a terminal, run: mail-wake status",
      keys: [], id: "system")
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
    let keys = rows.map(\.key).sorted()
    let counts =
      reminder && detail == .names
      ? wording.mergedTitle(count: rows.count, reminder: true)
      : wording.minimal(count: rows.count).title
    return WakeNotice(
      title: title, countsTitle: counts, body: body, keys: keys,
      id: keys.count == 1 ? "agent.\(keys[0])" : "merged")
  }
}
