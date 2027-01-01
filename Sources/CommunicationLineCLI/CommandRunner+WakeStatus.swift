import CommunicationLineDomain
import CommunicationLineStart
import CommunicationLineWire
import Foundation

/// What `status` and `state` say about the agents that can be woken. Both read files only, so a
/// service that is away hides nothing of it.
extension CommandRunner {
  struct WakeRow {
    let agent: String
    let state: String
    let reason: String?
    var todo: String { WakeAdvice.todo(state: state, reason: reason) }
  }

  /// One row for each agent that is switched on.
  func wakeRows(store: String) throws -> [WakeRow] {
    let folder = URL(fileURLWithPath: store, isDirectory: true)
    let enabled = try ConsentStore(storeFolder: folder).entries()
    guard !enabled.isEmpty else { return [] }
    let snapshot = readState(folder)
    return enabled.map { consent in
      let status = snapshot?.status(of: consent.agent) ?? AgentStatus(.unknown)
      return WakeRow(
        agent: consent.agent.rawValue, state: status.state.rawValue, reason: status.reason)
    }.sorted { $0.agent < $1.agent }
  }

  /// `autostart state`: the file of the runner as another program should understand it.
  func showWakeState(store: String, json: Bool) throws {
    let snapshot = readState(URL(fileURLWithPath: store, isDirectory: true))
    let agents = (snapshot?.agents ?? [:]).sorted { $0.key.rawValue < $1.key.rawValue }
    let known = snapshot?.agents != nil
    let stopped = StopFile(storeFolder: URL(fileURLWithPath: store, isDirectory: true)).isPresent()
    if json {
      let rows = agents.map { agent, status in
        WireValue.object([
          "agent": .string(agent.rawValue), "state": .string(status.state.rawValue),
          "reason": status.reason.map { .string($0) } ?? .null,
        ])
      }
      try printDocument([
        "known": .bool(known), "stopped": .bool(stopped), "agents": .array(rows),
      ])
      return
    }
    standardOutput("known: \(known ? "yes" : "no")")
    standardOutput("stopped: \(stopped ? "yes" : "no")")
    for (agent, status) in agents {
      standardOutput(
        Renderer.escaped(agent.rawValue) + "\t" + status.state.rawValue + "\t"
          + Renderer.escaped(status.reason ?? "-"))
    }
  }

  /// A file that cannot be read says nothing, which is what `unknown` means.
  private func readState(_ store: URL) -> StartStateReading.Snapshot? {
    do {
      return try StartStateReading.read(storeFolder: store, now: Date())
    } catch {
      standardError("the state of waking cannot be read: \(error)")
      return nil
    }
  }
}
