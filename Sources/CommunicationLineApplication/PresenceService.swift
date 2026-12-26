import CommunicationLineDomain
import Foundation

/// What a client session says about itself. The principal is not part of it: it is the one the token
/// belongs to.
public struct SessionReport: Equatable, Sendable {
  public let client: String
  public let coverage: ClientCoverage
  public let sessionID: String
  public let state: SessionState
  public let turn: TurnState
  public let processID: Int64?

  public init(
    client: String, coverage: ClientCoverage, sessionID: String,
    state: SessionState, turn: TurnState, processID: Int64?
  ) {
    self.client = client
    self.coverage = coverage
    self.sessionID = sessionID
    self.state = state
    self.turn = turn
    self.processID = processID
  }
}

public enum PresenceError: Error, Equatable {
  /// A value of the report that is not accepted; the text says which and why.
  case invalid(String)
}

/// The client sessions as they are now, for the documents that show them.
public protocol SessionReading {
  func current() throws -> [PrincipalID: Presence]
}

/// What else depends on the reports of a session. It is told inside the transaction that stores
/// the report, also about a report that is not stored.
public protocol SessionObserving {
  func observe(_ report: SessionReport, of agent: PrincipalID, at instant: Date) throws
}

/// Keeps what the client sessions of the principals report, and says which of them still run.
public struct PresenceService: SessionReading {
  public static let clientLimit = 40
  public static let sessionIDLimit = 200

  private let store: any PresenceStore
  private let authenticator: any Authenticating
  private let processes: any ProcessInspecting
  private let userID: UInt32
  private let clock: any WallClock
  private let observer: any SessionObserving
  private let transactions: any TransactionRunner

  /// Only a process of `userID` can stand for a session.
  public init(
    store: any PresenceStore, authenticator: any Authenticating,
    processes: any ProcessInspecting, userID: UInt32, clock: any WallClock,
    observer: any SessionObserving, transactions: any TransactionRunner
  ) {
    self.store = store
    self.authenticator = authenticator
    self.processes = processes
    self.userID = userID
    self.clock = clock
    self.observer = observer
    self.transactions = transactions
  }

  /// Stores `report` for the principal of `token`, replacing its last one, except that the end of
  /// another session leaves an open one as it is. The start time of the process is read here, so a
  /// client cannot claim one.
  public func report(_ report: SessionReport, token: CredentialToken) throws {
    guard case .principal(let principal) = try authenticator.authenticate(token) else {
      throw IdentityError.principalCredentialRequired
    }
    try Self.check(report)
    try transactions.atomically {
      try keep(report, of: principal)
    }
  }

  private func keep(_ report: SessionReport, of principal: Principal) throws {
    let stored = try store.presence(of: principal.id)
    let now = clock.now()
    let presence = Presence(
      client: report.client, coverage: report.coverage,
      sessionID: report.sessionID, state: report.state, turn: report.turn,
      process: try process(of: report), reportedAt: now,
      turnEndedAt: Self.turnEnd(of: report, after: stored, now: now))
    try observer.observe(report, of: principal.id, at: now)
    // The hook of an earlier session may run late; it says nothing about the one that replaced it.
    if presence.state == .ended, let stored,
      stored.state == .open, stored.sessionID != presence.sessionID
    {
      return
    }
    try store.save(presence, of: principal.id)
  }

  /// The end of a turn is the first idle report after a busy one of the same session.
  private static func turnEnd(of report: SessionReport, after stored: Presence?, now: Date)
    -> Date?
  {
    guard let stored, stored.sessionID == report.sessionID else { return nil }
    return stored.turn == .busy && report.turn == .idle ? now : stored.turnEndedAt
  }

  /// Every stored session as it is now: an `open` one whose process is gone, or whose process id
  /// runs something else since, is `ended`. Nothing is written.
  public func current() throws -> [PrincipalID: Presence] {
    try store.presences().mapValues(current)
  }

  private func current(_ presence: Presence) throws -> Presence {
    guard presence.state == .open else { return presence }
    if let process = presence.process,
      try processes.process(of: process.id)?.startMilliseconds == process.startMilliseconds
    {
      return presence
    }
    return Presence(
      client: presence.client, coverage: presence.coverage,
      sessionID: presence.sessionID, state: .ended, turn: presence.turn,
      process: presence.process, reportedAt: presence.reportedAt,
      turnEndedAt: presence.turnEndedAt)
  }

  private func process(of report: SessionReport) throws -> ClientProcess? {
    guard let number = report.processID else {
      guard report.state == .ended else {
        throw PresenceError.invalid("an open session needs client_pid")
      }
      return nil
    }
    guard let id = Int32(exactly: number), let running = try processes.process(of: id),
      running.userID == userID
    else {
      throw PresenceError.invalid("client_pid names no running process of the service's user")
    }
    return ClientProcess(id: id, startMilliseconds: running.startMilliseconds)
  }

  /// The characters that are not seen or that reorder a line, so an id cannot disguise itself.
  private static let hidden: Set<Unicode.GeneralCategory> = [
    .control, .format, .lineSeparator, .paragraphSeparator,
  ]

  private static func check(_ report: SessionReport) throws {
    let allowed = "abcdefghijklmnopqrstuvwxyz0123456789-".unicodeScalars
    guard (1...clientLimit).contains(report.client.utf8.count),
      report.client.unicodeScalars.allSatisfy({ allowed.contains($0) })
    else {
      throw PresenceError.invalid("client must be 1 to \(clientLimit) of a-z, 0-9 and hyphen")
    }
    guard (1...sessionIDLimit).contains(report.sessionID.utf8.count),
      !report.sessionID.unicodeScalars.contains(where: {
        hidden.contains($0.properties.generalCategory)
      })
    else {
      throw PresenceError.invalid(
        "session_id must be 1 to \(sessionIDLimit) bytes without control or format characters")
    }
  }
}
