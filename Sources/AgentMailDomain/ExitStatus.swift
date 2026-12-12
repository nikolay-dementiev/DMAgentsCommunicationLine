/// The exit statuses of `agent-mail` (interface version 1).
public enum ExitStatus: Int32, Sendable {
  case ok = 0
  case failed = 1
  case usage = 2
  /// Delivered or handled, but not on every channel it should have reached.
  case partial = 3
  /// A read completed from the channels that answered while another is degraded.
  case degraded = 4
  /// `wait` ended because a channel failed terminally.
  case channelFailure = 5
  /// `wait`: another waiter of this agent holds the lock.
  case alreadyWaiting = 6
}
