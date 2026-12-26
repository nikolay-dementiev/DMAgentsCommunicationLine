import CommunicationLineDomain
import Foundation

/// An agent with letters that a right to start counts and that no start has seen.
public struct PendingAgent: Sendable, Equatable {
  public let agent: PrincipalID
  public let kinds: [String]
  public let count: Int
  public let oldestAt: Date

  public init(agent: PrincipalID, kinds: [String], count: Int, oldestAt: Date) {
    self.agent = agent
    self.kinds = kinds
    self.count = count
    self.oldestAt = oldestAt
  }
}

/// A start as the service lists it.
public struct PastStartSummary: Sendable, Equatable {
  public let id: Int64
  public let agent: PrincipalID
  public let reservedAt: Date
  public let postedAt: Date?
  public let activityAt: Date?
  public let endedAt: Date?
  public let outcome: String?
  /// How many letters the start saw still wait; said for the greatest mark of the agent only.
  public let left: Int?
  /// When the oldest of those letters was sent.
  public let leftOldestAt: Date?

  public init(
    id: Int64, agent: PrincipalID, reservedAt: Date, postedAt: Date? = nil,
    activityAt: Date? = nil, endedAt: Date? = nil, outcome: String? = nil, left: Int? = nil,
    leftOldestAt: Date? = nil
  ) {
    self.id = id
    self.agent = agent
    self.reservedAt = reservedAt
    self.postedAt = postedAt
    self.activityAt = activityAt
    self.endedAt = endedAt
    self.outcome = outcome
    self.left = left
    self.leftOldestAt = leftOldestAt
  }
}

/// A refusal of the service that is not to be asked again at once.
public struct Refusal: Sendable, Equatable {
  public let reason: String
  public let retryAt: Date?
  public let at: Date
  public let sessionID: String
  public let count: Int
  public let oldestAt: Date

  public init(
    reason: String, retryAt: Date?, at: Date, sessionID: String, count: Int, oldestAt: Date
  ) {
    self.reason = reason
    self.retryAt = retryAt
    self.at = at
    self.sessionID = sessionID
    self.count = count
    self.oldestAt = oldestAt
  }
}

/// How long the rules wait. Limits of count and money are settings of the service; these are not.
public enum StartTimes {
  /// A turn must be over this long before a line is posted into its session.
  public static let quiet: TimeInterval = 120
  /// A letter waits this long before its agent is asked for.
  public static let letter: TimeInterval = 60
  /// A posted start with no activity after this long is not working.
  public static let activity: TimeInterval = 60
  /// An open start older than this is not resolved.
  public static let unresolved: TimeInterval = 30 * 60
  /// How long an agent may be said to be ready while its mail waits.
  public static let late: TimeInterval = 5 * 60
  /// A refusal that names no time is asked again after this long.
  public static let askAgain: TimeInterval = 5 * 60
  public static let look: TimeInterval = 15
}

public struct StartInput: Sendable {
  public let now: Date
  public let stopped: Bool
  public let kind: StartKind
  public let pending: [PendingAgent]
  public let starts: [PastStartSummary]
  public let readiness: [PrincipalID: Readiness]
  public let refusals: [PrincipalID: Refusal]

  public init(
    now: Date, stopped: Bool, kind: StartKind, pending: [PendingAgent],
    starts: [PastStartSummary], readiness: [PrincipalID: Readiness],
    refusals: [PrincipalID: Refusal]
  ) {
    self.now = now
    self.stopped = stopped
    self.kind = kind
    self.pending = pending
    self.starts = starts
    self.readiness = readiness
    self.refusals = refusals
  }
}

public struct StartPlan: Sendable, Equatable {
  /// The agents to reserve a start for now, the one that waited longest first.
  public let ask: [PrincipalID]
  public let states: [PrincipalID: AgentStatus]
  public let refusals: [PrincipalID: Refusal]
  public let lookAt: Date
}

/// What to do at one look. It has no clock, no file and no connection of its own.
public enum StartRules {
  public static func plan(_ input: StartInput) -> StartPlan {
    var plan = Draft(lookAt: input.now.addingTimeInterval(StartTimes.look))
    let pending = input.pending.filter { $0.kinds.contains(input.kind.rawValue) }
    let waiting = Dictionary(
      pending.map { ($0.agent, $0) }, uniquingKeysWith: { first, _ in first })
    let starts = Dictionary(grouping: input.starts, by: \.agent)

    for agent in Set(waiting.keys).union(starts.keys) {
      let history = starts[agent] ?? []
      let open = history.first { $0.endedAt == nil }
      let marked = history.first { ($0.left ?? 0) > 0 }
      guard waiting[agent] != nil || open != nil || marked != nil else { continue }
      if input.stopped {
        plan.states[agent] = AgentStatus(.off, "stopped")
      } else if let open {
        plan.states[agent] = status(
          ofOpen: open, letters: waiting[agent], seen: marked, now: input.now)
      } else if let letters = waiting[agent] {
        look(
          at: letters, last: history.max { $0.id < $1.id }, left: marked, input: input,
          into: &plan)
      } else {
        // A start saw the mail and ended; only a letter that comes later asks again.
        plan.states[agent] = AgentStatus(.held, "not_handled")
      }
    }
    let longestFirst = plan.ask.sorted {
      ($0.oldestAt, $0.agent.rawValue) < ($1.oldestAt, $1.agent.rawValue)
    }
    return StartPlan(
      ask: longestFirst.map(\.agent), states: plan.states, refusals: plan.refusals,
      lookAt: plan.lookAt)
  }

  /// What an agent is said to be after the service refused it.
  public static func status(after refusal: Refusal) -> AgentStatus? {
    switch refusal.reason {
    case "nothing_waits": return nil
    case "stopped": return AgentStatus(.off, "stopped")
    case "pair_limit", "agent_limit", "global_limit", "budget": return AgentStatus(.held, "limit")
    // A reason of a later service is a hold until it is known.
    default: return AgentStatus(.held, refusal.reason)
    }
  }

  private struct Draft {
    var ask: [PendingAgent] = []
    var states: [PrincipalID: AgentStatus] = [:]
    var refusals: [PrincipalID: Refusal] = [:]
    var lookAt: Date

    mutating func lookAgain(at date: Date, after now: Date) {
      if date > now { lookAt = min(lookAt, date) }
    }
  }

  private static func status(
    ofOpen start: PastStartSummary, letters: PendingAgent?, seen: PastStartSummary?, now: Date
  ) -> AgentStatus {
    if now.timeIntervalSince(start.reservedAt) >= StartTimes.unresolved {
      return AgentStatus(.held, "unresolved")
    }
    if let posted = start.postedAt, start.activityAt == nil,
      now.timeIntervalSince(posted) >= StartTimes.activity
    {
      return AgentStatus(.held, "no_activity")
    }
    // The oldest letter that waits, seen by a start or not.
    let since = [letters?.oldestAt, seen?.leftOldestAt].compactMap { $0 }.min()
    if let since, now.timeIntervalSince(since) > StartTimes.late {
      return AgentStatus(.held, "late")
    }
    return AgentStatus(.ready)
  }

  private static func look(
    at letters: PendingAgent, last: PastStartSummary?, left: PastStartSummary?, input: StartInput,
    into plan: inout Draft
  ) {
    let agent = letters.agent
    let sessionID: String
    let quietSince: Date
    switch input.readiness[agent] ?? .noAnswer {
    case .noAnswer:
      plan.states[agent] = AgentStatus(.unknown)
      return
    case .notReady(let reason):
      plan.states[agent] = AgentStatus(.held, reason)
      return
    case .ready(let session, let since):
      (sessionID, quietSince) = (session, since)
    }
    // The line of the last start never arrived: only a turn since then shows that it could now.
    if let last, last.outcome == "not_posted", let ended = last.endedAt, quietSince <= ended {
      plan.states[agent] = AgentStatus(.held, "not_posted")
      return
    }
    if let refusal = input.refusals[agent],
      holds(refusal, letters: letters, sessionID: sessionID, now: input.now)
    {
      plan.refusals[agent] = refusal
      plan.states[agent] = status(after: refusal)
      plan.lookAgain(
        at: refusal.retryAt ?? refusal.at.addingTimeInterval(StartTimes.askAgain), after: input.now)
      return
    }
    // Counted from the later of the two, and from nothing the runner remembers.
    // Mail an earlier start saw and left has waited since that start at least.
    let waitedSince = min(letters.oldestAt, left?.leftOldestAt ?? letters.oldestAt)
    let due = max(waitedSince, quietSince).addingTimeInterval(StartTimes.late)
    plan.states[agent] = input.now > due ? AgentStatus(.held, "late") : AgentStatus(.ready)
    let from = max(
      quietSince.addingTimeInterval(StartTimes.quiet),
      letters.oldestAt.addingTimeInterval(StartTimes.letter))
    if input.now >= from {
      plan.ask.append(letters)
    } else {
      plan.lookAgain(at: from, after: input.now)
    }
  }

  private static func holds(
    _ refusal: Refusal, letters: PendingAgent, sessionID: String, now: Date
  ) -> Bool {
    if let retryAt = refusal.retryAt { return now < retryAt }
    return refusal.count == letters.count && refusal.oldestAt == letters.oldestAt
      && refusal.sessionID == sessionID
      && now.timeIntervalSince(refusal.at) < StartTimes.askAgain
  }
}
