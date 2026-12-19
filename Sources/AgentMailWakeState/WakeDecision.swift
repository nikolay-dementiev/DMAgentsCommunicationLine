import Foundation

/// The rules of when the person is told, as one pure function of what was seen. Nothing here reads
/// a clock, a file or a service.
public enum WakeDecision {
  public static func decide(
    _ observation: AgentObservation, state: AgentState, now: Date, slept: Bool
  ) -> (WakeAction, AgentState) {
    if observation.paused || observation.total == 0 {
      return (.none, AgentState(wasListening: observation.delivery == .wakes))
    }
    switch observation.delivery {
    case .wakes:
      return (.none, AgentState(wasListening: true))
    case .turnEnd(let reportedAt) where now.timeIntervalSince(reportedAt) < WakeLimits.staleTurn:
      return (.none, AgentState(wasListening: false))
    case .turnEnd, .nothing:
      return unreachable(observation, state: state, now: now, slept: slept)
    }
  }

  private static func unreachable(
    _ observation: AgentObservation, state: AgentState, now: Date, slept: Bool
  ) -> (WakeAction, AgentState) {
    var next = clamped(state, to: now)
    if next.epochStart == nil {
      next = AgentState()
      next.epochStart = now
      next.graceLength = state.wasListening ? WakeLimits.wokenGrace : WakeLimits.grace
    }
    next.wasListening = false
    for (source, count) in next.noticed {
      next.noticed[source] = min(count, observation.pending[source] ?? 0)
    }
    guard let told = next.told else {
      if slept { next.epochStart = now }
      guard let start = next.epochStart, now.timeIntervalSince(start) >= next.graceLength else {
        return (.none, next)
      }
      return (.notify, noticing(&next, observation, at: now))
    }
    let rose = observation.pending.contains { $0.value > (next.noticed[$0.key] ?? 0) }
    next.risenAt = rose ? (next.risenAt ?? now) : nil
    guard now.timeIntervalSince(told) >= WakeLimits.reminderInterval else { return (.none, next) }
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
    return state
  }
}
