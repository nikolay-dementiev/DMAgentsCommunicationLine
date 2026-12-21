import AgentMailApplication
import AgentMailDomain
import Foundation

extension CommlineChannel: MailWaitSource {
  public var channel: ChannelID { .commline }

  /// One `commline wait --timeout N`. Exit 0 is mail, 9 is the timeout, 3 means nothing is
  /// listening (transient); everything else would fail the same way again.
  public func wait(timeout limit: Duration) async throws -> WaitResult {
    let seconds = max(1, Int(limit.components.seconds) + (limit.components.attoseconds > 0 ? 1 : 0))
    let result = try await execute(
      ["wait", "--timeout", String(seconds)], limit: limit + .seconds(5))
    if Task.isCancelled { throw CancellationError() }
    switch result.status {
    case 0: return .mail
    case 9: return .timedOut
    default:
      let fault = CommlineFault.error(for: result, timeout: limit + .seconds(5))
      if result.status == 3 || result.timedOut { throw WaitFailure.unreachable("\(fault)") }
      throw WaitFailure.terminal("\(fault)")
    }
  }
}
