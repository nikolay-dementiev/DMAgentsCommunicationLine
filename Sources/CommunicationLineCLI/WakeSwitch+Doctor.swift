import CommunicationLineDomain
import CommunicationLineSetup
import CommunicationLineStart
import CommunicationLineWire
import Foundation

/// What `setup doctor` looks at for waking. It changes nothing.
extension WakeSwitch {
  /// Nothing on a machine where waking was never switched on.
  func doctorChecks() -> [DoctorCheck] {
    let consentFile = store.appendingPathComponent("start/consent.json").path
    guard FileManager.default.fileExists(atPath: consentFile) else { return [] }
    do {
      let enabled = try consents.entries()
      let token = try ownerToken()
      var checks = try rightChecks(enabled, token: token)
      guard !enabled.isEmpty else { return checks }
      checks += try machineChecks()
      for consent in enabled { checks.append(try agentCheck(consent, token: token)) }
      return checks
    } catch {
      let reason = (error as? CommandFailure)?.message ?? "\(error)"
      return [problem("wake.check", "waking could not be looked at: \(reason)")]
    }
  }

  /// A right without a consent wakes nobody and should not exist; a consent without a right
  /// says an agent is woken that is not.
  private func rightChecks(_ enabled: [Consent], token: String) throws -> [DoctorCheck] {
    let fields = try ask("start_rule.list", token: token)
    guard case .array(let rows)? = fields["rules"] else { throw unreadable("start_rule.list") }
    let live = try rows.compactMap { row -> (agent: String, rule: Int64)? in
      guard case .object(let rule) = row, case .string(let agent)? = rule["agent"],
        case .integer(let id)? = rule["id"]
      else { throw unreadable("start_rule.list") }
      if case .integer? = rule["revoked_at_ms"] { return nil }
      return (agent, id)
    }
    let allowed = Set(live.map(\.agent))
    let consented = Set(enabled.map(\.agent.rawValue))
    let withoutRight = consented.subtracting(allowed).sorted().map {
      problem(
        "wake.right", "\($0) is switched on and has no right to be woken",
        look: "commline autostart disable --agent \($0), then enable it again")
    }
    let withoutConsent = allowed.subtracting(consented).sorted().map {
      problem(
        "wake.consent", "\($0) has a right to be woken that nobody switched on here",
        look: removal(of: $0, in: live))
    }
    return withoutRight + withoutConsent
  }

  /// `disable` does not touch a right given by hand.
  private func removal(of agent: String, in live: [(agent: String, rule: Int64)]) -> String {
    live.filter { $0.agent == agent }.map { "commline autostart disallow \($0.rule)" }
      .joined(separator: ", ")
  }

  private func machineChecks() throws -> [DoctorCheck] {
    var checks: [DoctorCheck] = []
    if try !host.starterLoaded() {
      checks.append(
        problem(
          "wake.job", "the program that wakes sessions is not loaded",
          look: "switching an agent on again loads it: commline autostart enable"))
    }
    if try StartStateReading.read(storeFolder: store, now: Date())?.agents == nil {
      checks.append(
        problem(
          "wake.state", "the program that wakes sessions has not reported lately",
          look: "commline autostart log"))
    }
    do {
      let file = store.appendingPathComponent("start/\(StarterProgram.tokenName)").path
      _ = try ask("start.waiting", token: try runner.tokenReader.read(tokenFile: file))
    } catch {
      let reason = (error as? CommandFailure)?.message ?? "\(error)"
      checks.append(
        problem(
          "wake.token", "the token of the program that wakes sessions does not work: \(reason)",
          look: "commline autostart disable --all, then enable the agents again"))
    }
    return checks
  }

  private func agentCheck(_ consent: Consent, token: String) throws -> DoctorCheck {
    let id = consent.agent.rawValue
    do {
      try ready(try find(id, token: token))
    } catch let failure as CommandFailure {
      return problem("wake.agent", "\(id) cannot be woken: \(failure.message)")
    }
    return DoctorCheck(
      id: "wake.agent", subject: "Waking", state: .ok, text: "\(id) is ready to be woken")
  }

  private func problem(_ id: String, _ text: String, look: String = "") -> DoctorCheck {
    DoctorCheck(id: id, subject: "Waking", state: .problem, text: text, look: look)
  }
}
