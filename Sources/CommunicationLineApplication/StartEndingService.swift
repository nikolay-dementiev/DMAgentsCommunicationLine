import CommunicationLineDomain
import Foundation

/// Why a report about a start was refused. Nothing is changed when one of these is thrown.
public enum StartReportError: Error, Equatable {
  case unknownStart(Int64)
  case ended(Int64)
  case alreadyPosted(Int64)
}

/// Ends the starts: by what the starter says it did, and by what the woken session reports.
public struct StartEndingService: SessionObserving {
  private let ledger: any StartLedger
  private let processes: any ProcessInspecting
  private let authenticator: any Authenticating
  private let clock: any WallClock

  public init(
    ledger: any StartLedger, processes: any ProcessInspecting,
    authenticator: any Authenticating, clock: any WallClock
  ) {
    self.ledger = ledger
    self.processes = processes
    self.authenticator = authenticator
    self.clock = clock
  }

  /// The starter alone knows whether the line was posted, so its first word is taken whatever ended
  /// the start before. The same word twice changes nothing; the other word is refused.
  public func report(start id: Int64, result: StartResult, starterToken: CredentialToken) throws {
    guard case .starter = try authenticator.authenticate(starterToken) else {
      throw IdentityError.starterCredentialRequired
    }
    try ledger.atomically {
      guard let progress = try ledger.progress(ofStart: id) else {
        throw StartReportError.unknownStart(id)
      }
      switch result {
      case .posted:
        if progress.isPosted { return }
        guard progress.outcome != .notPosted else { throw StartReportError.ended(id) }
        try ledger.markPosted(start: id, at: clock.now())
      case .notPosted:
        if progress.outcome == .notPosted { return }
        guard !progress.isPosted else { throw StartReportError.alreadyPosted(id) }
        try ledger.markNotPosted(start: id, at: clock.now())
      }
    }
  }

  /// A report moves only the start of its own session, with one exception: a process holds one
  /// session, so another one open in the same process replaces it. Any report of the agent ends a
  /// start whose client is gone.
  public func observe(_ report: SessionReport, of agent: PrincipalID, at instant: Date) throws {
    guard let start = try ledger.openStart(of: agent) else { return }
    if report.sessionID == start.sessionID {
      if report.state == .ended {
        try ledger.end(start: start.id, as: .sessionEnded, at: instant)
        return
      }
      if report.turn == .busy {
        try ledger.markActivity(start: start.id, at: instant)
      } else if report.turn == .idle, start.hasActivity {
        try ledger.end(start: start.id, as: .turnEnded, at: instant)
        return
      }
    }
    guard try processes.isRunning(start.process) else {
      try ledger.end(start: start.id, as: .processGone, at: instant)
      return
    }
    if report.state == .open, report.sessionID != start.sessionID,
      report.processID == Int64(start.process.id)
    {
      try ledger.end(start: start.id, as: .sessionEnded, at: instant)
    }
  }
}
