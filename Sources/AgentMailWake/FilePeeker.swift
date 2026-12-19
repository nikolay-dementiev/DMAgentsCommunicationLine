import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import Foundation

public enum PeekOutcome: Equatable, Sendable {
  case count(Int)
  /// What went wrong, for the caller to reduce to a category. It may hold a piece of the
  /// mailbox, so it is never logged or shown.
  case fault(String)
}

/// How many items of a file mailbox are unhandled. It reads the mailbox and the ledger of the
/// agent and writes nothing.
public protocol FilePeeker: Sendable {
  func unhandled(_ settings: AgentSettings) async -> PeekOutcome
}

private struct SilentEvents: EventLog {
  func record(_ event: Event) {}
}

/// A runner for a set that has no commline channel: it can never be asked to start a program.
private struct NoProcesses: ProcessRunner {
  struct Refused: Error {}
  func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult { throw Refused() }
}

/// The real peek: the file channel of the facade, counted the way `agent-mail inbox` counts.
public struct ChannelFilePeeker: FilePeeker {
  public init() {}

  public func unhandled(_ settings: AgentSettings) async -> PeekOutcome {
    let stack = ChannelSetBuilder(
      runner: NoProcesses(), timeout: .seconds(2), strictCursor: true, complain: { _ in }
    ).build(settings: settings, events: SilentEvents(), routeOverride: nil)
    let report = await stack.set.peek()
    if !report.degraded.isEmpty {
      return .fault(report.degraded.map(\.reason).joined(separator: "; "))
    }
    return .count(report.items.count)
  }
}
