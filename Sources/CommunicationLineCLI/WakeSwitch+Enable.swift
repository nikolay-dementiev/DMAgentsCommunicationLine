import CommunicationLineDomain
import CommunicationLineStart
import CommunicationLineWire
import Foundation

extension WakeSwitch {
  // MARK: - Enable

  func enable(agent wanted: String, families: [String], principals: [String]) throws {
    // Before anything is read or asked: an agent's own tools give it no terminal.
    guard host.isInteractive else {
      throw failure("autostart enable asks you a question and needs a real terminal")
    }
    let token = try ownerToken()
    let agent = try find(wanted, token: token)
    try ready(agent)
    let sources = try wantedSources(agent, families, principals, token: token)
    let byHand = try rightsByHand(agent, beside: sources.map(\.key), token: token)
    let screen = WakeScreen(
      agent: agent.label, sources: sources.map(\.words) + byHand, limits: try limits(token: token),
      mailWakeEnabled: host.mailWakeEnabled)
    screen.lines.forEach(runner.standardOutput)
    guard host.ask("Type yes to switch waking on: ") == "yes" else {
      throw failure("not switched on: the answer was not yes")
    }
    try switchOn(agent, sources: sources.map(\.key), token: token)
    runner.standardOutput("waking is on for \(agent.label)")
    runner.standardOutput(
      "a session that is open now is woken after its next turn; one that you resume, too")
    runner.standardOutput(
      "a session is woken only after about \(Self.wait(StartTimes.quiet)) of silence, and a letter waits"
        + " at least \(Self.wait(StartTimes.letter))")
  }

  private static func wait(_ time: TimeInterval) -> String {
    let seconds = Int(time)
    guard seconds % 60 == 0 else { return "\(seconds) seconds" }
    return seconds == 60 ? "1 minute" : "\(seconds / 60) minutes"
  }

  /// Rights that stay whatever is asked for now, so the screen names them too.
  private func rightsByHand(_ agent: Agent, beside sources: [String], token: String) throws
    -> [String]
  {
    let made = try record(of: agent.id)?.madeRules ?? []
    return try rules(of: agent.id, token: token).map(\.source)
      .filter { !made.contains($0) && !sources.contains($0) }
      .map { "\(Renderer.escaped($0)), allowed by hand" }
  }

  private func record(of agent: PrincipalID) throws -> Consent? {
    try consents.records().first { $0.agent == agent }
  }

  /// The consent comes first: it wakes nobody without a right, and it lists what is to be taken
  /// back if this run ends here.
  private func switchOn(_ agent: Agent, sources: [String], token: String) throws {
    let wasOn = try consents.entry(of: agent.id) != nil
    let earlier = try record(of: agent.id)
    let current = try rules(of: agent.id, token: token)
    let existing = current.map(\.source)
    // What an earlier yes allowed and this one does not name.
    let dropped = current.filter {
      (earlier?.madeRules.contains($0.source) ?? false) && !sources.contains($0.source)
    }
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
      // A job that runs holds the token it started with.
      let runs = try host.starterLoaded()
      if !runs || issuedToken {
        // Before the load: one that fails half way leaves a plist to take back.
        loadedJob = !runs
        try host.loadStarter()
      }
      for rule in dropped {
        _ = try ask("start_rule.remove", ["id": .integer(rule.id)], token: token)
      }
    } catch {
      let left = takeBack(
        agent, made: missing, wasOn: wasOn, wasKnown: earlier != nil, issuedToken: issuedToken,
        loadedJob: loadedJob, token: token)
      let rest =
        left.isEmpty
        ? "what this run made was taken back" : "left in place: " + left.joined(separator: ", ")
      throw failure("not switched on: \(words(of: error)); \(rest)")
    }
  }

  /// What could not be taken back, in words.
  private func takeBack(
    _ agent: Agent, made: [String], wasOn: Bool, wasKnown: Bool, issuedToken: Bool,
    loadedJob: Bool, token: String
  ) -> [String] {
    var left: [String] = []
    func attempt(_ what: String, _ work: () throws -> Void) {
      do { try work() } catch { left.append("\(what) (\(words(of: error)))") }
    }
    if loadedJob { attempt("the job of the starter") { try host.unloadStarter() } }
    if issuedToken {
      attempt("the starter token") {
        _ = try ask("starter.revoke", token: token)
        try starterToken.remove()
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
        // A record from before this run still says what is to be taken back.
        if left.isEmpty, !wasKnown { try consents.forget(agent.id) }
      }
    }
    return left
  }
}
