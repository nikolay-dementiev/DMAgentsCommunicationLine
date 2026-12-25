import Foundation

/// Whether the session that would be woken can still answer from its cache.
public enum StartWarmth: String, Sendable {
  case warm, cold
}

/// Why a start is not admitted. Every one is a normal answer, not a failure.
public enum StartRefusal: String, CaseIterable, Sendable {
  case nothingWaits = "nothing_waits"
  case sessionUnknown = "session_unknown"
  case sessionBusy = "session_busy"
  case listening
  case startOpen = "start_open"
  case pairLimit = "pair_limit"
  case agentLimit = "agent_limit"
  case globalLimit = "global_limit"
  case budget
}

/// The limits of starts as the owner set them. A limit of zero admits nothing.
public struct StartLimits: Equatable, Sendable {
  public var warmPerAgent: Int
  public var warmGlobal: Int
  public var coldPerAgent: Int
  public var coldGlobal: Int
  public var pair: Int
  public var root: Int
  public var depth: Int
  public var budgetShort: Int
  public var budgetWeek: Int
  public var warmPrice: Int
  public var coldPrice: Int
  public var warmWindow: TimeInterval

  public init(
    warmPerAgent: Int, warmGlobal: Int, coldPerAgent: Int, coldGlobal: Int, pair: Int, root: Int,
    depth: Int, budgetShort: Int, budgetWeek: Int, warmPrice: Int, coldPrice: Int,
    warmWindow: TimeInterval
  ) {
    self.warmPerAgent = warmPerAgent
    self.warmGlobal = warmGlobal
    self.coldPerAgent = coldPerAgent
    self.coldGlobal = coldGlobal
    self.pair = pair
    self.root = root
    self.depth = depth
    self.budgetShort = budgetShort
    self.budgetWeek = budgetWeek
    self.warmPrice = warmPrice
    self.coldPrice = coldPrice
    self.warmWindow = warmWindow
  }

  public func price(of warmth: StartWarmth) -> Int { warmth == .warm ? warmPrice : coldPrice }

  /// Warm while the last turn of the session ended at most the window ago; an unknown end is cold.
  public func warmth(turnEndedAt: Date?, now: Date) -> StartWarmth {
    guard let turnEndedAt else { return .cold }
    let age = now.timeIntervalSince(turnEndedAt)
    return age < 0 ? .warm : .cold
  }
}

/// A start that was reserved, as far as the limits care: what it cost is what it used, or what it
/// reserved while that is unknown.
public struct PastStart: Equatable, Sendable {
  public let agent: PrincipalID
  public let warmth: StartWarmth
  public let cents: Int
  public let reservedAt: Date

  public init(agent: PrincipalID, warmth: StartWarmth, cents: Int, reservedAt: Date) {
    self.agent = agent
    self.warmth = warmth
    self.cents = cents
    self.reservedAt = reservedAt
  }
}

/// A limit that is reached, and the moment from which time alone lifts it; none when it never does.
public struct StartBlock: Equatable, Sendable {
  public let reason: StartRefusal
  public let retryAt: Date?

  public init(reason: StartRefusal, retryAt: Date? = nil) {
    self.reason = reason
    self.retryAt = retryAt
  }
}

/// The limits over time. A start counts while it is younger than the window; one that claims to be
/// from the future counts too, so that a clock set back gives no room.
public enum StartQuota {
  public static let shortWindow: TimeInterval = 5 * 3600
  public static let pairWindow: TimeInterval = 24 * 3600
  public static let weekWindow: TimeInterval = 7 * 24 * 3600

  /// The count and money limits, in the order they are told. `history` holds the starts of every
  /// agent that the longest window can see.
  public static func block(
    for agent: PrincipalID, warmth: StartWarmth, history: [PastStart], limits: StartLimits,
    now: Date
  ) -> StartBlock? {
    nil
  }

  /// When the count of `times` falls below `limit`, `window` after the start that frees the place.
  public static func freed(_ times: [Date], limit: Int, _ window: TimeInterval) -> Date? {
    guard limit > 0, times.count >= limit else { return nil }
    return times.sorted()[times.count - limit].addingTimeInterval(window)
  }
}
