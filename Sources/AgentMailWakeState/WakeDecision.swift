import Foundation

/// The rules of when the person is told, as one pure function of what was seen. Nothing here reads
/// a clock, a file or a service.
public enum WakeDecision {
  public static func decide(
    _ observation: AgentObservation, state: AgentState, now: Date, slept: Bool
  ) -> (WakeAction, AgentState) {
    if observation.paused {
      return (.none, AgentState(wasListening: observation.delivery == .wakes))
    }
    var base = clamped(state, to: now)
    track(&base, observation, now: now)
    if observation.total == 0 {
      // The batch is over; only the wake of the agent is remembered.
      var next = AgentState(wasListening: base.wasListening)
      next.wokenAt = base.wokenAt
      return (.none, next)
    }
    switch observation.delivery {
    case .wakes:
      return (.none, reachable(base, observation))
    case .turnEnd(let reportedAt) where isFresh(reportedAt, now: now):
      return (.none, reachable(base, observation))
    case .turnEnd, .nothing:
      return unreachable(observation, state: base, now: now, slept: slept)
    }
  }

  /// A report from the future is a clock that was set right since, not a turn in progress: it
  /// would hide the mail for as long as the clock was ahead. A few seconds of skew are allowed.
  private static let skew: TimeInterval = 60

  private static func isFresh(_ reportedAt: Date, now: Date) -> Bool {
    let age = now.timeIntervalSince(reportedAt)
    return age >= -skew && age < WakeLimits.staleTurn
  }

  /// The mail is reachable now: what was told stays told, and the grace starts afresh when the
  /// mail is unreachable again. Everything that happens between two turns is one batch.
  private static func reachable(_ state: AgentState, _ observation: AgentObservation)
    -> AgentState
  {
    var next = state
    next.epochStart = nil
    next.risenAt = nil
    lower(&next, to: observation)
    return next
  }

  /// A parked waiter that is gone woke its agent, unless the session says it ended, even when the
  /// mail it woke for is already read by the next look: the agent is working, and the next mail
  /// waits as long as the notice would for this one.
  private static func track(_ state: inout AgentState, _ observation: AgentObservation, now: Date) {
    if observation.delivery == .wakes {
      state.wasListening = true
      state.wokenAt = nil
    } else {
      if state.wasListening { state.wokenAt = observation.sessionEnded ? nil : now }
      state.wasListening = false
    }
  }

  private static func lower(_ state: inout AgentState, to observation: AgentObservation) {
    for (source, count) in state.noticed {
      state.noticed[source] = min(count, observation.pending[source] ?? 0)
    }
  }

  private static func unreachable(
    _ observation: AgentObservation, state: AgentState, now: Date, slept: Bool
  ) -> (WakeAction, AgentState) {
    var next = state
    if next.epochStart == nil {
      next.epochStart = now
    }
    lower(&next, to: observation)
    if next.told == nil, slept { next.epochStart = now }
    let ready = settled(next, now: now) && !observation.starting
    guard let told = next.told else {
      guard ready else { return (.none, next) }
      return (.notify, noticing(&next, observation, at: now))
    }
    let rose = observation.pending.contains { $0.value > (next.noticed[$0.key] ?? 0) }
    next.risenAt = rose ? (next.risenAt ?? now) : nil
    guard ready, now.timeIntervalSince(told) >= WakeLimits.reminderInterval else {
      return (.none, next)
    }
    if rose {
      guard let risen = next.risenAt, now.timeIntervalSince(risen) >= WakeLimits.grace else {
        return (.none, next)
      }
      return (.notify, noticing(&next, observation, at: now))
    }
    guard next.reminders < WakeLimits.reminders else { return (.none, next) }
    next.told = now
    next.reminders += 1
    return (.remind, next)
  }

  /// The grace has run out, and the agent that was woken has had its half hour.
  private static func settled(_ state: AgentState, now: Date) -> Bool {
    guard let start = state.epochStart, now.timeIntervalSince(start) >= WakeLimits.grace else {
      return false
    }
    if let woken = state.wokenAt, now.timeIntervalSince(woken) < WakeLimits.wokenWait {
      return false
    }
    return true
  }

  private static func noticing(
    _ state: inout AgentState, _ observation: AgentObservation, at now: Date
  ) -> AgentState {
    state.told = now
    state.reminders = 0
    state.noticed = observation.pending
    state.risenAt = nil
    return state
  }

  /// A time after `now` means the clock went back: the schedule restarts from now rather than
  /// waiting for a moment that may be hours away.
  private static func clamped(_ state: AgentState, to now: Date) -> AgentState {
    var state = state
    if let time = state.epochStart, time > now { state.epochStart = now }
    if let time = state.told, time > now { state.told = now }
    if let time = state.risenAt, time > now { state.risenAt = now }
    if let time = state.wokenAt, time > now { state.wokenAt = now }
    return state
  }
}
