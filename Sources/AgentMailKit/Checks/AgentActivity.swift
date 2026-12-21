import AgentMailAdapters
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import Foundation

/// The kit reads mail the way the facade does but writes no events of its own.
struct NoEvents: EventLog {
  func record(_ event: Event) {}
}

/// Mail an agent has not handled yet, read the way the facade reads it.
enum AgentActivity {
  /// Unhandled entries in the agent's file mailbox, or `nil` when it has none or it cannot be
  /// read. Commline is left out on purpose: the caller asks the directory for its count.
  static func unhandledFileEntries(
    master: MasterFile, agent: String, timeout: Duration,
    complain: @escaping @Sendable (String) -> Void
  ) async -> Int? {
    guard master.agents[agent]?.file != nil else { return nil }
    do {
      var document =
        try JSONSerialization.jsonObject(with: try master.viewDocument(for: agent))
        as? [String: Any] ?? [:]
      document["commline"] = NSNull()
      let settings = try AgentSettings.parse(
        try JSONSerialization.data(withJSONObject: document))
      let stack = ChannelSetBuilder(
        runner: FoundationProcessRunner(), timeout: timeout, complain: complain
      ).build(settings: settings, events: NoEvents(), routeOverride: nil)
      let report = await stack.set.peek()
      guard !report.unreachable else {
        complain(
          "the file channel of \(agent) did not answer: "
            + report.degraded.map(\.reason).joined(separator: "; "))
        return nil
      }
      return report.items.filter { $0.channels.contains(.file) }.count
    } catch {
      complain("cannot count the file mail of \(agent): \(error)")
      return nil
    }
  }
}
