import CommunicationLineDomain
/// What the system says about a process that runs.
public struct RunningProcess: Equatable, Sendable {
  public let startMilliseconds: Int64
  public let userID: UInt32

  public init(startMilliseconds: Int64, userID: UInt32) {
    self.startMilliseconds = startMilliseconds
    self.userID = userID
  }
}

/// Looks a process up by its id.
public protocol ProcessInspecting: Sendable {
  /// The process with this id, or nil when none runs. A process that has exited and is not yet
  /// collected does not run.
  func process(of id: Int32) throws -> RunningProcess?
}

extension ProcessInspecting {
  /// Whether that very process still runs: an id used again by a later process does not count.
  public func isRunning(_ process: ClientProcess) throws -> Bool {
    try self.process(of: process.id)?.startMilliseconds == process.startMilliseconds
  }
}
