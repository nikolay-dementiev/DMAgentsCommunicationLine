import Foundation

/// How the service says mail reaches a principal. A notification of the person is not a value of
/// it: the service cannot know whether one will come.
public enum ServiceReach: String, Sendable, Equatable {
  case wakes
  case turnEnd = "turn_end"
  case none
}

/// How mail reaches an agent, all things put together. `notify` is true only when the person is
/// told by `mail-wake` and nothing else delivers the mail.
public struct ComposedReach: Equatable, Sendable {
  public enum State: String, Sendable, Equatable {
    case wakes
    case turnEnd = "turn_end"
    case notify
    case none
  }

  public let state: State
  /// Why nothing reaches the agent, when that is the answer.
  public let reason: String?

  public static func compose(
    service: ServiceReach?, waiterParked: Bool, heartbeatFresh: Bool, paused: Bool, seen: Bool
  ) -> ComposedReach {
    if service == .wakes || waiterParked { return ComposedReach(state: .wakes, reason: nil) }
    if service == .turnEnd { return ComposedReach(state: .turnEnd, reason: nil) }
    if !heartbeatFresh {
      return ComposedReach(state: .none, reason: "mail-wake is not running")
    }
    if paused { return ComposedReach(state: .none, reason: "notifications are paused") }
    if !seen {
      return ComposedReach(state: .none, reason: "no source of mail-wake sees this agent")
    }
    return ComposedReach(state: .notify, reason: nil)
  }
}
