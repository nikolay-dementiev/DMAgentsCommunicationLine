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

  public init(pending: [String: Int], delivery: Delivery, paused: Bool) {
    self.pending = pending
    self.delivery = delivery
    self.paused = paused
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
  public var epochStart: Date?
  public var graceLength: TimeInterval = 0
  public var told: Date?
  public var reminders = 0
  /// The count per source known at the last notice, lowered whenever the count falls.
  public var noticed: [String: Int] = [:]
  /// When a count first rose above the noticed one.
  public var risenAt: Date?

  public init(wasListening: Bool = false) { self.wasListening = wasListening }
}
