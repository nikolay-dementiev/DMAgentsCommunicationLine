import CommunicationLineDomain
import CommunicationLineStart
import CommunicationLineWire
import Foundation

extension WakeSwitch {
  // MARK: - Disable

  func disable(agent wanted: String?) throws {
    let records = try consents.records()
    var targets = records.map(\.agent)
    var label = "all agents"
    if let wanted {
      label = wanted
      if records.contains(where: { $0.agent.rawValue == wanted }) {
        targets = [PrincipalID(wanted)]
      } else {
        targets = [try find(wanted, token: try ownerToken()).id]
      }
    }
    var left: [String] = []
    var wasOn = false
    for agent in targets {
      // First, and at once: from here on nothing is written for it and nobody is ready.
      guard let consent = try consents.switchOff(agent) else { continue }
      wasOn = true
      try SessionFiles(storeFolder: store).removeAll(of: agent)
      do {
        try takeBackRules(of: consent)
        try consents.forget(agent)
      } catch {
        left.append("the rights of \(agent.rawValue) (\(words(of: error)))")
      }
    }
    if try consents.entries().isEmpty { left += stopStarter() }
    guard left.isEmpty else {
      throw failure(
        "waking is off, but this is left: \(left.joined(separator: ", ")); run this again")
    }
    runner.standardOutput(wasOn ? "waking is off for \(label)" : "waking was not on for \(label)")
  }

  /// A disabled principal keeps no consent entry and no session file.
  func forgetDisabled() throws {
    let records = try consents.records()
    guard !records.isEmpty else { return }
    guard case .array(let rows)? = try ask("principal.list", token: try ownerToken())["principals"]
    else { throw unreadable("principal.list") }
    let enabled = Set(
      rows.compactMap { row -> String? in
        guard case .object(let fields) = row, case .string(let id)? = fields["id"],
          fields["enabled"] != .bool(false)
        else { return nil }
        return id
      })
    for consent in records where !enabled.contains(consent.agent.rawValue) {
      try disable(agent: consent.agent.rawValue)
    }
  }

  private func takeBackRules(of consent: Consent) throws {
    let token = try ownerToken()
    for rule in try rules(of: consent.agent, token: token) {
      if consent.madeRules.contains(rule.source) {
        _ = try ask("start_rule.remove", ["id": .integer(rule.id)], token: token)
      } else {
        runner.standardOutput(
          Renderer.escaped(
            "left, because you allowed it yourself: rule \(rule.id) \(rule.source)"))
      }
    }
  }

  /// After the last agent nothing of the starter stays.
  private func stopStarter() -> [String] {
    var left: [String] = []
    do {
      try host.unloadStarter()
    } catch {
      left.append("the job of the starter (\(words(of: error)))")
    }
    guard starterToken.exists else { return left }
    do {
      // The file goes only after the service took the token back.
      do {
        _ = try ask("starter.revoke", token: try ownerToken())
      } catch {
        left.append("the starter token in the service (\(words(of: error)))")
      }
      try starterToken.remove()
    } catch {
      left.append("the starter token file (\(words(of: error)))")
    }
    return left
  }
}
