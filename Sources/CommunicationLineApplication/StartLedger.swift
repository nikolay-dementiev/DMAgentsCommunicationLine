import CommunicationLineDomain
import Foundation

/// An open start and the client it waits for.
public struct OpenStartRecord: Equatable, Sendable {
  public let id: Int64
  public let process: ClientProcess

  public init(id: Int64, process: ClientProcess) {
    self.id = id
    self.process = process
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
/// reach, every one of its roots has starts left, and no earlier start of the agent noted it as a
/// reason or as shown.
public protocol StartLedger: TransactionRunner {
  func openStart(of agent: PrincipalID) throws -> OpenStartRecord?
  func endAsProcessGone(start id: Int64, at instant: Date) throws
  /// The senders of the candidate letters of `agent`.
  func candidateSenders(of agent: PrincipalID, within reach: StartReach) throws -> Set<PrincipalID>
  /// For each sender, when the starts of `agent` that its letters were a reason of were reserved.
  func pairStarts(of agent: PrincipalID, after instant: Date) throws -> [PrincipalID: [Date]]
  /// Every start reserved after `instant`.
  func starts(after instant: Date) throws -> [PastStart]
  /// Writes the start and notes every pending letter of its agent: a candidate of a sender not in
  /// `blocked` as a reason, which charges its roots; any other as shown.
  ///
  /// - Returns: the id of the start and how many letters were a reason.
  func reserve(_ start: NewStart, within reach: StartReach, blocked: Set<PrincipalID>) throws
    -> (id: Int64, letters: Int)
}
