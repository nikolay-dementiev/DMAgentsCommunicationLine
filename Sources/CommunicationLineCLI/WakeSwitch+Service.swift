import CommunicationLineDomain
import CommunicationLineStart
import CommunicationLineWire
import Foundation

extension WakeSwitch {
  // MARK: - The service

  func ask(
    _ operation: String, _ arguments: [String: WireValue] = [:], token: String
  ) throws -> [String: WireValue] {
    let socket = (host.storeFolder as NSString).appendingPathComponent(ServiceFiles.socketName)
    let result = try runner.exchange(
      WireRequest(token: token, operation: operation, arguments: arguments), socket: socket,
      deadline: Date().addingTimeInterval(Self.patience))
    guard case .object(let fields) = result else { throw unreadable(operation) }
    return fields
  }

  func ownerToken() throws -> String {
    if let givenToken { return givenToken }
    let file = tokenFile ?? (host.storeFolder as NSString).appendingPathComponent("owner.token")
    let token = try runner.tokenReader.read(tokenFile: file)
    return token
  }

  func find(_ wanted: String, token: String) throws -> Agent {
    guard case .array(let rows)? = try ask("principal.list", token: token)["principals"] else {
      throw unreadable("principal.list")
    }
    for row in rows {
      guard case .object(let fields) = row, case .string(let id)? = fields["id"],
        case .string(let family)? = fields["family"], case .string(let name)? = fields["name"]
      else { throw unreadable("principal.list") }
      if wanted == id || wanted == "\(family)/\(name)" {
        return Agent(id: PrincipalID(id), family: family, name: name)
      }
    }
    throw failure("there is no agent \(wanted)")
  }

  func ready(_ agent: Agent) throws {
    do {
      _ = try host.requireReady(agentID: agent.id.rawValue, name: agent.name) { path in
        let own = try ask("whoami", token: try runner.tokenReader.read(tokenFile: path))
        guard case .string(let id)? = own["principal_id"] else { throw unreadable("whoami") }
        return id
      }
    } catch let refusal as WakeRefusal {
      throw failure("\(refusal.why). The way out: \(refusal.wayOut)")
    }
  }

  func wantedSources(
    _ agent: Agent, _ families: [String], _ principals: [String], token: String
  ) throws -> [(key: String, words: String)] {
    var sources = [("family:\(agent.family)", "family \(agent.family)")]
    for family in families where family != agent.family {
      sources.append(("family:\(family)", "family \(family)"))
    }
    for wanted in principals {
      let other = try find(wanted, token: token)
      sources.append(("principal:\(other.id.rawValue)", other.label))
    }
    return sources.map { (key: $0.0, words: $0.1) }
  }

  func rules(of agent: PrincipalID, token: String) throws -> [Rule] {
    let fields = try ask("start_rule.list", ["agent": .string(agent.rawValue)], token: token)
    guard case .array(let rows)? = fields["rules"] else { throw unreadable("start_rule.list") }
    return try rows.compactMap { row in
      guard case .object(let rule) = row, case .integer(let id)? = rule["id"],
        case .string(let kind)? = rule["source_kind"], case .string(let source)? = rule["source"]
      else { throw unreadable("start_rule.list") }
      // A revoked right stays in the list.
      if case .integer? = rule["revoked_at_ms"] { return nil }
      return Rule(id: id, source: "\(kind):\(source)")
    }
  }

  func add(_ source: String, agent: PrincipalID, token: String) throws {
    let parts = source.split(separator: ":", maxSplits: 1).map(String.init)
    var arguments: [String: WireValue] = [
      "agent": .string(agent.rawValue), "kind": .string("wake"),
    ]
    arguments[parts[0] == "family" ? "source_family" : "source_principal"] = .string(parts[1])
    _ = try ask("start_rule.add", arguments, token: token)
  }

  func limits(token: String) throws -> WakeScreen.Limits {
    guard case .array(let rows)? = try ask("setting.list", token: token)["settings"] else {
      throw unreadable("setting.list")
    }
    var values: [String: Int64] = [:]
    for row in rows {
      guard case .object(let setting) = row, case .string(let key)? = setting["key"],
        case .integer(let value)? = setting["value"]
      else { continue }
      values[key] = value
    }
    func value(_ key: String) throws -> Int64 {
      guard let found = values[key] else { throw failure("the setting \(key) cannot be read") }
      return found
    }
    return WakeScreen.Limits(
      warmAgent: try value("limits.starts.warm.principal"),
      warmAll: try value("limits.starts.warm.global"),
      coldAgent: try value("limits.starts.cold.principal"),
      coldAll: try value("limits.starts.cold.global"),
      weekBudget: try value("limits.starts.budget.week"),
      warmPrice: try value("starts.price.warm"), coldPrice: try value("starts.price.cold"),
      warmWindow: try value("starts.warm_window"))
  }

  // MARK: - Words

  func failure(_ message: String) -> CommandFailure {
    CommandFailure(.commlineFailed, message)
  }

  func unreadable(_ operation: String) -> CommandFailure {
    CommandFailure(.invalidResponse, "the answer to \(operation) cannot be read")
  }

  func words(of error: any Error) -> String {
    (error as? CommandFailure)?.message ?? "\(error)"
  }
}
