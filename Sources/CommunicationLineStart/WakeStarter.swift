import CommunicationLineApplication
import CommunicationLineDomain
import Foundation

/// The consents a starter reads.
public protocol ConsentReading {
  func entries() throws -> [Consent]
}

/// The session files a starter reads and tidies.
public protocol SessionKeeping {
  func listing() throws -> SessionListing
  func removeLeftovers() throws
  func remove(_ record: SessionRecord, readIn listing: SessionListing) throws
  func discard(_ listing: SessionListing) throws
}

extension ConsentStore: ConsentReading {}
extension SessionFiles: SessionKeeping {}

/// Puts one line into the inbox of a client session.
public protocol InboxPosting {
  /// Nothing is sent unless the program at the other end is `process`.
  func post(_ line: Data, to path: String, expecting process: ClientProcess) -> PostOutcome
}

/// Wakes an open session that has been silent, by one fixed line in its inbox.
public struct WakeStarter: Starter {
  public let kind = StartKind.wake

  /// The one line: nothing about the mail is in it.
  private static let line = Data(
    (#"{"type":"user","message":{"role":"user","content":"Mail is waiting. Run your mail command."}}"#
      + "\n").utf8)

  private let consents: any ConsentReading
  private let sessions: any SessionKeeping
  private let processes: any ProcessInspecting
  private let poster: any InboxPosting
  private let log: any StartLogging

  public init(
    consents: any ConsentReading, sessions: any SessionKeeping, processes: any ProcessInspecting,
    poster: any InboxPosting, log: any StartLogging
  ) {
    self.consents = consents
    self.sessions = sessions
    self.processes = processes
    self.poster = poster
    self.log = log
  }

  public func readiness(of agent: PrincipalID) -> Readiness {
    switch look(at: agent) {
    case .ready(let record, _): return .ready(sessionID: record.sessionID, quietSince: record.since)
    case .notReady(let reason): return .notReady(reason: reason)
    }
  }

  /// Everything is read and checked again: the session may have moved on since it was admitted.
  public func start(_ reservation: Reservation) -> PostOutcome {
    switch look(at: reservation.agent) {
    case .notReady(let reason): return .notPosted(reason: reason)
    case .ready(let record, let inbox):
      guard record.sessionID == reservation.sessionID else {
        return .notPosted(reason: "session_changed")
      }
      return poster.post(Self.line, to: inbox, expecting: record.process)
    }
  }

  public func stop(start: Int64) -> StopOutcome { .cannotBeStopped }

  // MARK: - The look

  private enum Look {
    case ready(SessionRecord, inbox: String)
    case notReady(String)
  }

  private func look(at agent: PrincipalID) -> Look {
    do {
      return try lookOrFail(at: agent)
    } catch {
      log.note("sessions_unreadable", agent: agent, start: nil)
      return .notReady("session_unclear")
    }
  }

  private func lookOrFail(at agent: PrincipalID) throws -> Look {
    try sessions.removeLeftovers()
    let numbers = Dictionary(
      try consents.entries().map { ($0.agent, $0.number) }, uniquingKeysWith: max)
    let listing = try sessions.listing()
    var living: [SessionRecord] = []
    for record in listing.records {
      // A file of an earlier consent, or of a process that is gone, says nothing any more.
      if numbers[record.agent] == record.consent,
        try processes.isRunning(record.process)
      {
        living.append(record)
      } else {
        try sessions.remove(record, readIn: listing)
      }
    }
    // Nobody can say whose such a file was, so this look is sure about nobody.
    guard listing.unusable.isEmpty else {
      try sessions.discard(listing)
      return .notReady("session_unclear")
    }
    guard numbers[agent] != nil else { return .notReady("not_enabled") }
    let own = living.filter { $0.agent == agent }
    guard let record = own.first else { return .notReady("no_session") }
    guard own.count == 1 else { return .notReady("two_sessions") }
    if let reason = Self.obstacle(of: record) { return .notReady(reason) }
    guard let inbox = record.inbox, !inbox.isEmpty else { return .notReady("no_inbox") }
    return .ready(record, inbox: inbox)
  }

  /// Why the session may not be woken, by what it said about itself.
  private static func obstacle(of record: SessionRecord) -> String? {
    guard record.turn == .idle else { return "turn_open" }
    switch record.end {
    case .finished: break
    case .interrupted: return "interrupted"
    case .failed: return "turn_failed"
    case nil: return "no_turn_yet"
    }
    switch record.background {
    case .none: break
    case .some: return "background_work"
    case .unknown: return "session_unclear"
    }
    switch record.permissions {
    case .asked: return nil
    case .skipped: return "permission_checks_off"
    case .unknown: return "session_unclear"
    }
  }
}
