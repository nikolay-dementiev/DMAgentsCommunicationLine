import CommunicationLineDomain
import Foundation

public enum ReserveAnswer: Sendable, Equatable {
  case admitted(start: Int64)
  case refused(reason: String, retryAt: Date?)
}

public enum StartServiceError: Error, Equatable {
  case unreachable
  /// The service said no, with its error code.
  case refused(String)
  case unreadable
}

/// What the runner asks the service.
public protocol StartService {
  /// Every agent with letters that count, all pages.
  func pending() throws -> [PendingAgent]
  /// Of each agent its newest start and the one with the greatest mark.
  func latestStarts() throws -> [PastStartSummary]
  func reserve(agent: PrincipalID, kind: StartKind, sessionID: String) throws -> ReserveAnswer
  func report(start: Int64, posted: Bool) throws
}
