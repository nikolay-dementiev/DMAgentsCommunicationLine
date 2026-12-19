import Foundation

/// Every limit of `mail-wake`, in one place; `docs/agent-mail/wake.md` lists them and a test
/// compares the two.
public enum WakeLimits {
  /// How often each source is looked at.
  public static let listInterval: TimeInterval = 60
  public static let fileInterval: TimeInterval = 15

  /// How long mail waits with nothing delivering it before the person is told, and the longer wait
  /// for a session whose waiter has just ended with mail pending: that session is working on it.
  public static let grace: TimeInterval = 120
  public static let wokenGrace: TimeInterval = 30 * 60
  public static let reminderInterval: TimeInterval = 30 * 60
  public static let reminders = 3
  public static let notificationsPerHour = 10

  /// A hooked busy turn older than this is taken as ended: a prompt nobody sees, a killed client.
  public static let staleTurn: TimeInterval = 4 * 60 * 60
  /// A gap between two decision ticks of this length is a sleep, not a slow timer.
  public static let sleepGap: TimeInterval = 5 * 60

  /// A source that fails for this long is told to the person once.
  public static let failureNotice: TimeInterval = 60 * 60
  public static let pauseNotice: TimeInterval = 7 * 24 * 60 * 60
  /// A heartbeat older than this many list intervals is stale.
  public static let heartbeatIntervals = 3

  public static let notifierTimeout = Duration.seconds(5)
  public static let childTimeout = Duration.seconds(10)
  public static let childOutputBytes = 4 * 1_048_576
  public static let childErrorBytes = 8_192
  public static let rows = 2_000
  public static let peeksPerTick = 64
  public static let pauseEntries = 1_000
  public static let stateBytes = 1_048_576
  public static let logBytes = 1_048_576
}
