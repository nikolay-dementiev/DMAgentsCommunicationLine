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

  public init(
    id: Int64, agent: PrincipalID, reservedAt: Date, postedAt: Date? = nil,
    activityAt: Date? = nil, endedAt: Date? = nil, outcome: String? = nil, left: Int? = nil
  ) {
    self.id = id
    self.agent = agent
    self.reservedAt = reservedAt
    self.postedAt = postedAt
    self.activityAt = activityAt
    self.endedAt = endedAt
    self.outcome = outcome
    self.left = left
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
    StartPlan(ask: [], states: [:], refusals: [:], lookAt: input.now)
  }

  /// What an agent is said to be after the service refused it.
  public static func status(after refusal: Refusal) -> AgentStatus? { nil }
}
