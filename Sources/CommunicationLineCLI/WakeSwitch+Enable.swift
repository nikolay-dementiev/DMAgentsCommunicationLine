import CommunicationLineDomain
import CommunicationLineStart
import CommunicationLineWire
import Foundation

extension WakeSwitch {
  // MARK: - Enable

  func enable(agent wanted: String, families: [String], principals: [String]) throws {
    // Before anything is read or asked: an agent has no terminal to type on.
    guard host.isInteractive else {
      throw failure("autostart enable asks you a question and needs a real terminal")
    }
    let token = try ownerToken()
    let agent = try find(wanted, token: token)
    try ready(agent)
    let sources = try wantedSources(agent, families, principals, token: token)
    let screen = WakeScreen(
      agent: agent.label, sources: sources.map(\.words), limits: try limits(token: token),
      mailWakeEnabled: host.mailWakeEnabled)
    screen.lines.forEach(runner.standardOutput)
    guard host.ask("Type yes to switch waking on: ") == "yes" else {
      throw failure("not switched on: the answer was not yes")
    }
    try switchOn(agent, sources: sources.map(\.key), token: token)
    runner.standardOutput("waking is on for \(agent.label)")
    runner.standardOutput(
      "a session that is open now is woken after its next turn; one that you resume, too")
  }

  /// The consent comes first: it wakes nobody without a right, and it lists what is to be taken
  /// back if this run ends here.
  private func switchOn(_ agent: Agent, sources: [String], token: String) throws {
    let wasOn = try consents.entry(of: agent.id) != nil
    let existing = try rules(of: agent.id, token: token).map(\.source)
    let missing = sources.filter { !existing.contains($0) }
    var issuedToken = false
    var loadedJob = false
    do {
      try consents.add(agent.id, madeRules: missing)
      for source in missing { try add(source, agent: agent.id, token: token) }
      if !starterToken.exists {
        let fields = try ask("starter.issue", token: token)
        guard case .string(let secret)? = fields["token"] else {
          throw failure("the service gave no starter token")
        }
        issuedToken = true
        try starterToken.write(secret)
      }
      if try !host.starterLoaded() {
        try host.loadStarter()
        loadedJob = true
      }
    } catch {
      let left = takeBack(
        agent, made: missing, wasOn: wasOn, issuedToken: issuedToken, loadedJob: loadedJob,
        token: token)
      let rest =
        left.isEmpty
        ? "what this run made was taken back" : "left in place: " + left.joined(separator: ", ")
      throw failure("not switched on: \(words(of: error)); \(rest)")
    }
  }

  /// What could not be taken back, in words.
  private func takeBack(
    _ agent: Agent, made: [String], wasOn: Bool, issuedToken: Bool, loadedJob: Bool, token: String
  ) -> [String] {
    var left: [String] = []
    func attempt(_ what: String, _ work: () throws -> Void) {
      do { try work() } catch { left.append("\(what) (\(words(of: error)))") }
    }
    if loadedJob { attempt("the job of the starter") { try host.unloadStarter() } }
    if issuedToken {
      attempt("the starter token") {
        try starterToken.remove()
        _ = try ask("starter.revoke", token: token)
      }
    }
    attempt("rights to start") {
      for rule in try rules(of: agent.id, token: token) where made.contains(rule.source) {
        _ = try ask("start_rule.remove", ["id": .integer(rule.id)], token: token)
      }
    }
    // An agent that was on before this run stays on.
    if !wasOn {
      attempt("the consent entry") {
        try consents.switchOff(agent.id)
        if left.isEmpty { try consents.forget(agent.id) }
      }
    }
    return left
  }
}
