import Foundation

/// How mail reaches an agent, as far as the service or a hook says. A notification of the person
/// is never a value of it: only this program knows whether one will come.
public enum Delivery: Equatable, Sendable {
  /// A waiter is parked: new mail starts a turn now.
  case wakes
  /// A hooked turn is running; its client shows mail when the turn ends. The time is when the
  /// session last reported.
  case turnEnd(reportedAt: Date)
  case nothing
}

/// What one tick saw of one agent.
public struct AgentObservation: Equatable, Sendable {
  /// The count of unhandled mail per source (`commline`, `file`).
  public var pending: [String: Int]
  public var delivery: Delivery
  public var paused: Bool
  /// The session of the agent reported that it ended: nobody is reading the mail it had open.
  public var sessionEnded: Bool
  /// A session of the agent is about to be woken, so the person need not be told yet.
  public var starting: Bool

  public init(
    pending: [String: Int], delivery: Delivery, paused: Bool, sessionEnded: Bool = false,
    starting: Bool = false
  ) {
    self.pending = pending
    self.delivery = delivery
    self.paused = paused
    self.sessionEnded = sessionEnded
    self.starting = starting
  }

  /// The larger count, never the sum: a dual agent has the same mail in both places.
  public var total: Int { pending.values.max() ?? 0 }
}

public enum WakeAction: Equatable, Sendable {
  case none
  /// The first notice of a batch.
  case notify
  /// The same batch, still unhandled.
  case remind
}

/// What `WakeDecision` remembers of one agent between ticks. It holds counts and times only.
public struct AgentState: Equatable, Codable, Sendable {
  /// The last tick saw a parked waiter: a waiter that then ends with mail pending woke its agent.
  public var wasListening = false
  /// When the waiter was found gone after it had been parked: the agent was woken then.
  public var wokenAt: Date?
  public var epochStart: Date?
  public var told: Date?
  public var reminders = 0
  /// The count per source known at the last notice, lowered whenever the count falls.
  public var noticed: [String: Int] = [:]
  /// When a count first rose above the noticed one.
  public var risenAt: Date?
  /// The counts of the last tick that saw this agent. A source that fails for a tick leaves its
  /// count here, so that a missing count is not read as zero.
  public var pending: [String: Int] = [:]

  public init(wasListening: Bool = false) { self.wasListening = wasListening }
}
