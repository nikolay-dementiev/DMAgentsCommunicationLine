import CommunicationLineDomain
import Foundation

/// The files and the clock a runner works with.
public struct StartRunnerFiles {
  let journal: any StartJournal
  let state: any StartStateWriting
  let log: any StartLogging
  let isStopped: () -> Bool

  public init(
    journal: any StartJournal, state: any StartStateWriting, log: any StartLogging,
    isStopped: @escaping () -> Bool
  ) {
    self.journal = journal
    self.state = state
    self.log = log
    self.isStopped = isStopped
  }
}

/// Looks at what waits and starts one agent after the other. Everything it remembers can be lost:
/// the service and the journal hold what matters.
public final class StartRunner {
  public init(
    service: any StartService, starter: any Starter, files: StartRunnerFiles,
    now: @escaping () -> Date
  ) {}

  /// One look; returns when to look again.
  public func look() -> Date { Date(timeIntervalSince1970: 0) }

  public func run(until isCancelled: () -> Bool, pause: (TimeInterval) -> Void) {}
}
