import CommunicationLineDomain
import Foundation

/// A start that was admitted.
public struct StartReservation: Equatable, Sendable {
  public let start: Int64
  public let letters: Int
  public let warmth: StartWarmth
  public let reservedCents: Int

  public init(start: Int64, letters: Int, warmth: StartWarmth, reservedCents: Int) {
    self.start = start
    self.letters = letters
    self.warmth = warmth
    self.reservedCents = reservedCents
  }
}

/// The answer to a request to start. Both are normal.
public enum StartAnswer: Equatable, Sendable {
  case admitted(StartReservation)
  case refused(StartBlock)
}

/// Decides whether an agent may be started now, and reserves the start when it may. The starter
/// only asks: what counts, how warm the session is and what it costs are decided here.
public struct StartAdmissionService {
  private let ledger: any StartLedger
  private let presence: any PresenceStore
  private let principals: any PrincipalDirectory
  private let processes: any ProcessInspecting
  private let waits: any ListeningRegistry
  private let authenticator: any Authenticating
  private let settings: SettingsService
  private let stop: any StartStopReading
  private let clock: any WallClock
  private let wall: any WallClock

  /// `waits` holds the parked waits only: a run that follows the event stream is not a wait.
  /// `clock` measures the windows; `wall` is the clock that writes turn ends and that the starter
  /// reads.
  public init(
    ledger: any StartLedger, presence: any PresenceStore, principals: any PrincipalDirectory,
    processes: any ProcessInspecting, waits: any ListeningRegistry,
    authenticator: any Authenticating, settings: SettingsService, clock: any WallClock,
    wall: any WallClock, stop: any StartStopReading
  ) {
    self.stop = stop
    self.ledger = ledger
    self.presence = presence
    self.principals = principals
    self.processes = processes
    self.waits = waits
    self.authenticator = authenticator
    self.settings = settings
    self.clock = clock
    self.wall = wall
  }

  public func reserve(
    agent: PrincipalID, kind: String, sessionID: String, starterToken: CredentialToken
  ) throws -> StartAnswer {
    guard case .starter = try authenticator.authenticate(starterToken) else {
      throw IdentityError.starterCredentialRequired
    }
    guard let kind = StartKind(rawValue: kind) else { throw StartRuleError.unsupportedKind(kind) }
    // Before everything else, so that a stopped service looks at nothing and writes nothing.
    guard !stop.isStopped() else { return refused(.stopped) }
    return try ledger.atomically {
      guard try principals.principal(id: agent) != nil else {
        throw IdentityError.unknownPrincipal(agent)
      }
      let now = clock.now()
      let answer = try decide(agent: agent, kind: kind, sessionID: sessionID, now: now)
      return onWallClock(answer, now: now)
    }
  }

  /// A moment to retry at is told to a program that only knows the wall clock.
  private func onWallClock(_ answer: StartAnswer, now: Date) -> StartAnswer {
    guard case .refused(let block) = answer, let retryAt = block.retryAt else { return answer }
    return .refused(
      StartBlock(
        reason: block.reason, retryAt: wall.now().addingTimeInterval(retryAt.timeIntervalSince(now))
      ))
  }

  private func decide(agent: PrincipalID, kind: StartKind, sessionID: String, now: Date) throws
    -> StartAnswer
  {
    if let start = try ledger.openStart(of: agent) {
      // Before anything else: a starter that lost the answer learns the id whatever else is true.
      guard try !processes.isRunning(start.process) else {
        return .refused(StartBlock(reason: .startOpen, openStart: start.isPosted ? nil : start.id))
      }
      try ledger.end(start: start.id, as: .processGone, at: now)
    }
    let limits = try startLimits()
    let reach = StartReach(depth: limits.depth, root: limits.root)
    let senders = try ledger.candidateSenders(of: agent, within: reach)
    guard !senders.isEmpty else { return refused(.nothingWaits) }
    guard let session = try presence.presence(of: agent), session.sessionID == sessionID,
      session.state == .open, let process = session.process, try processes.isRunning(process)
    else { return refused(.sessionUnknown) }
    guard session.turn == .idle else { return refused(.sessionBusy) }
    guard waits.listeningSince(agent) == nil else { return refused(.listening) }
    let pairs = try ledger.pairStarts(of: agent, after: now - StartQuota.pairWindow)
    let blocked = senders.filter { (pairs[$0]?.count ?? 0) >= limits.pair }
    guard blocked.count < senders.count else {
      let moments = blocked.compactMap {
        StartQuota.freed(pairs[$0] ?? [], limit: limits.pair, StartQuota.pairWindow)
      }
      return .refused(StartBlock(reason: .pairLimit, retryAt: moments.min()))
    }
    let warmth = limits.warmth(turnEndedAt: session.turnEndedAt, now: wall.now())
    let history = try ledger.starts(after: now - StartQuota.weekWindow)
    if let block = StartQuota.block(
      for: agent, warmth: warmth, history: history, limits: limits, now: now)
    {
      return .refused(block)
    }
    let start = NewStart(
      agent: agent, kind: kind, sessionID: sessionID, process: process, reservedAt: now,
      warmth: warmth, cents: limits.price(of: warmth))
    let written = try ledger.reserve(start, within: reach, blocked: blocked)
    return .admitted(
      StartReservation(
        start: written.id, letters: written.letters, warmth: warmth, reservedCents: start.cents))
  }

  private func refused(_ reason: StartRefusal) -> StartAnswer {
    .refused(StartBlock(reason: reason))
  }

  private func startLimits() throws -> StartLimits {
    func value(_ key: String) throws -> Int {
      guard case .integer(let configured) = try settings.serviceValue(of: key),
        let number = Int(exactly: configured), number >= 0
      else { throw MessagingError.invalidSetting(key: key) }
      return number
    }
    return StartLimits(
      warmPerAgent: try value("limits.starts.warm.principal"),
      warmGlobal: try value("limits.starts.warm.global"),
      coldPerAgent: try value("limits.starts.cold.principal"),
      coldGlobal: try value("limits.starts.cold.global"),
      pair: try value("limits.starts.pair"), root: try value("limits.starts.root"),
      depth: try value("limits.starts.depth"),
      budgetShort: try value("limits.starts.budget.short"),
      budgetWeek: try value("limits.starts.budget.week"),
      warmPrice: try value("starts.price.warm"), coldPrice: try value("starts.price.cold"),
      warmWindow: TimeInterval(try value("starts.warm_window")))
  }
}
