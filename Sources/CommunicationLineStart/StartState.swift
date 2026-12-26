import Foundation

/// Whether an agent will be woken by itself.
public enum AgentStartState: String, Sendable, Equatable {
  /// It will be asked by itself.
  case ready
  /// It waits for something the person may have to see.
  case held
  /// Nothing starts it: no live rule, or everything is stopped.
  case off
  /// The service or the starter does not answer.
  case unknown
}

public struct AgentStatus: Sendable, Equatable {
  public let state: AgentStartState
  public let reason: String?

  public init(_ state: AgentStartState, _ reason: String? = nil) {
    self.state = state
    self.reason = reason
  }
}
