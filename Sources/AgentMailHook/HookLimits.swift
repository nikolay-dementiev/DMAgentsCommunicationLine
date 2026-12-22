import Foundation

/// Every limit of `mail-hook`, in one place; `docs/agent-mail/hooks.md` lists them.
public enum HookLimits {
  /// Forced turns of one agent, all its sessions together.
  public static let blocksPerHour = 6
  public static let blocksPerDay = 20

  /// The whole program, and its two slow parts.
  public static let deadline = Duration.seconds(3)
  public static let scriptTimeout = Duration.milliseconds(800)
  public static let channelTimeout = Duration.milliseconds(1200)
  /// One presence report, which runs before the state is written and the answer is printed.
  public static let presenceTimeout = Duration.milliseconds(500)

  /// Each slow part of a command that a person typed and waits for: `bind` and `check`.
  public static let personTimeout = Duration.seconds(10)

  public static let inputBytes = 1_048_576
  public static let mailboxBytes = 8 * 1_048_576
  /// What recording a forced turn and saying it may take after the deadline was put aside.
  public static let commitBudget = Duration.seconds(1)
  public static let ledgerBytes = 4_194_304
  public static let stateBytes = 1_048_576
  public static let configBytes = 262_144

  /// How many parents above the hook are looked at for the client's process.
  public static let ancestorDepth = 12

  public static let stateRetention: TimeInterval = 14 * 24 * 60 * 60
}
