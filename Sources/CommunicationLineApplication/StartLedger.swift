import CommunicationLineDomain
import Foundation

/// An open start and the client it waits for.
public struct OpenStartRecord: Equatable, Sendable {
  public let id: Int64
  public let sessionID: String
  public let process: ClientProcess
  /// Whether the session has begun a turn since the reservation.
  public let hasActivity: Bool
  /// Whether the starter said it posted the line.
  public let isPosted: Bool

  public init(
    id: Int64, sessionID: String, process: ClientProcess, hasActivity: Bool, isPosted: Bool
  ) {
    self.id = id
    self.sessionID = sessionID
    self.process = process
    self.hasActivity = hasActivity
    self.isPosted = isPosted
  }
}

/// How far a start has come.
public struct StartProgress: Equatable, Sendable {
  public let isPosted: Bool
  public let outcome: StartOutcome?

  public init(isPosted: Bool, outcome: StartOutcome?) {
    self.isPosted = isPosted
    self.outcome = outcome
  }
}

/// What a letter has to stay under to be a reason to start.
public struct StartReach: Equatable, Sendable {
  public let depth: Int
  public let root: Int

  public init(depth: Int, root: Int) {
    self.depth = depth
    self.root = root
  }
}

/// A start about to be reserved.
public struct NewStart: Equatable, Sendable {
  public let agent: PrincipalID
  public let kind: StartKind
  public let sessionID: String
  public let process: ClientProcess
  public let reservedAt: Date
  public let warmth: StartWarmth
  public let cents: Int

  public init(
    agent: PrincipalID, kind: StartKind, sessionID: String, process: ClientProcess,
    reservedAt: Date, warmth: StartWarmth, cents: Int
  ) {
    self.agent = agent
    self.kind = kind
    self.sessionID = sessionID
    self.process = process
    self.reservedAt = reservedAt
    self.warmth = warmth
    self.cents = cents
  }
}

/// What admitting a start needs from persistence. Everything runs inside ``atomically(_:)``, so
/// that what was checked is what is written.
///
/// A letter is a candidate while a live rule of its agent covers it, its depth is known and within
/// reach, every one of its roots has starts left, and no earlier start of the agent has seen it.
public protocol StartLedger: TransactionRunner {
  func openStart(of agent: PrincipalID) throws -> OpenStartRecord?
  /// Ends an open start.
  func end(start id: Int64, as outcome: StartOutcome, at instant: Date) throws
  /// Nobody was woken: the start, open or ended, costs nothing, gives back the mail it saw and is
  /// charged to no root. It keeps the time it ended and still counts as a start.
  func markNotPosted(start id: Int64, at instant: Date) throws
  func markActivity(start id: Int64, at instant: Date) throws
  func markPosted(start id: Int64, at instant: Date) throws
  func progress(ofStart id: Int64) throws -> StartProgress?
  /// The senders of the candidate letters of `agent`.
  func candidateSenders(of agent: PrincipalID, within reach: StartReach) throws -> Set<PrincipalID>
  /// For each sender, when the starts of `agent` that its letters were a reason of were reserved.
  func pairStarts(of agent: PrincipalID, after instant: Date) throws -> [PrincipalID: [Date]]
  /// Every start reserved after `instant`.
  func starts(after instant: Date) throws -> [PastStart]
  /// Writes the start and marks all pending mail of its agent as seen. The candidates of senders not
  /// in `blocked` are its reasons: they give it their senders, depth and roots, which it is charged
  /// for.
  ///
  /// - Returns: the id of the start and how many letters were a reason.
  func reserve(_ start: NewStart, within reach: StartReach, blocked: Set<PrincipalID>) throws
    -> (id: Int64, letters: Int)
}
