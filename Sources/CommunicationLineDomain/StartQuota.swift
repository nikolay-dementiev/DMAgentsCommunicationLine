import Foundation

/// Whether the session that would be woken can still answer from its cache.
public enum StartWarmth: String, Sendable {
  case warm, cold
}

/// Why a start is not admitted. Every one is a normal answer, not a failure.
public enum StartRefusal: String, CaseIterable, Sendable {
  /// The person stopped all starts.
  case stopped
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
    return age >= 0 && age <= warmWindow ? .warm : .cold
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
  /// The open start in the way, while the starter has said nothing about it.
  public let openStart: Int64?

  public init(reason: StartRefusal, retryAt: Date? = nil, openStart: Int64? = nil) {
    self.reason = reason
    self.retryAt = retryAt
    self.openStart = openStart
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
    let recent = history.filter {
      $0.warmth == warmth && now.timeIntervalSince($0.reservedAt) < shortWindow
    }
    let (perAgent, global) =
      warmth == .warm
      ? (limits.warmPerAgent, limits.warmGlobal) : (limits.coldPerAgent, limits.coldGlobal)
    let own = recent.filter { $0.agent == agent }.map(\.reservedAt)
    if own.count >= perAgent {
      return StartBlock(reason: .agentLimit, retryAt: freed(own, limit: perAgent, shortWindow))
    }
    if recent.count >= global {
      return StartBlock(
        reason: .globalLimit, retryAt: freed(recent.map(\.reservedAt), limit: global, shortWindow))
    }
    return money(price: limits.price(of: warmth), history: history, limits: limits, now: now)
  }

  /// When the count of `times` falls below `limit`, `window` after the start that frees the place.
  public static func freed(_ times: [Date], limit: Int, _ window: TimeInterval) -> Date? {
    guard limit > 0, times.count >= limit else { return nil }
    return times.sorted()[times.count - limit].addingTimeInterval(window)
  }

  private static func money(price: Int, history: [PastStart], limits: StartLimits, now: Date)
    -> StartBlock?
  {
    var blocked = false
    var retry: [Date?] = []
    for (budget, window) in [(limits.budgetShort, shortWindow), (limits.budgetWeek, weekWindow)] {
      let counted = history.filter { now.timeIntervalSince($0.reservedAt) < window }
        .sorted { $0.reservedAt < $1.reservedAt }
      var sum = counted.reduce(0) { $0 + $1.cents }
      // A budget of zero admits nothing, a price of zero included.
      guard budget == 0 || sum + price > budget else { continue }
      blocked = true
      var free: Date?
      if budget > 0, price <= budget {
        for start in counted {
          sum -= start.cents
          if sum + price <= budget {
            free = start.reservedAt.addingTimeInterval(window)
            break
          }
        }
      }
      retry.append(free)
    }
    guard blocked else { return nil }
    // Time lifts the refusal only when it lifts every budget that is full.
    let moments = retry.compactMap { $0 }
    return StartBlock(reason: .budget, retryAt: moments.count == retry.count ? moments.max() : nil)
  }
}
