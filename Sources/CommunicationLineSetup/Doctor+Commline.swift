import CommunicationLineInstall
import CommunicationLineWire
import Foundation

/// The agents on commline: what the service holds for them.
extension Doctor {
  /// What the owner is told, read once.
  struct Store {
    let principals: [[String: WireValue]]
    let grants: [[String: WireValue]]
    let rules: [[String: WireValue]]
  }

  private func ask(_ operation: String, token: String) throws -> [String: WireValue] {
    let response = try connect(layout.socketURL.path).exchange(
      WireRequest(token: token, operation: operation, arguments: [:]))
    guard response.failure == nil, case .object(let fields)? = response.result else {
      throw ProbeFailure(description: "\(operation) was refused")
    }
    return fields
  }

  private static func list(_ fields: [String: WireValue], _ key: String) throws
    -> [[String: WireValue]]
  {
    guard case .array(let items)? = fields[key] else {
      throw ProbeFailure(description: "the answer has no \(key)")
    }
    return items.compactMap { if case .object(let item) = $0 { item } else { nil } }
  }

  /// Nil when nothing of the store can be said; the check says why.
  func service(_ checks: inout [DoctorCheck]) -> Store? {
    let token: String
    do {
      token = try ownerToken()
    } catch {
      // Recovering replaces the token, so it is offered only when the home has lost its own.
      let there = files.kind(of: layout.ownerTokenURL.path) == .file
      checks.append(
        .problem(
          "service", "Service", "the owner token cannot be read: \(error)",
          fix: there ? [] : [commlineProgram, "owner", "recover"] + homeWords,
          look: there ? "the token file that was given" : ""))
      return nil
    }
    do {
      let store = Store(
        principals: try Self.list(try ask("principal.list", token: token), "principals"),
        grants: try Self.list(try ask("grant.list", token: token), "grants"),
        rules: try Self.list(try ask("rule.list", token: token), "rules"))
      checks.append(.ok("service", "Service", "running"))
      return store
    } catch {
      checks.append(
        .problem(
          "service", "Service", "it does not answer: \(error)",
          look: "the log \(layout.logURL.path); `commline install\(atHome)` starts it again"))
      return nil
    }
  }

  private static func text(_ value: WireValue?) -> String {
    if case .string(let text)? = value { text } else { "" }
  }

  private func owner(_ words: [String]) -> [String] {
    [commlineProgram] + words + [
      "--store", layout.storeFolder.path, "--token-file", layout.ownerTokenURL.path,
    ]
  }

  private func tokenFile(_ id: String) -> String {
    layout.storeFolder.appendingPathComponent("agents/\(id).token").path
  }

  /// `credential issue` writes no file that is there, so a dead one is moved aside first.
  private func newToken(for id: String) -> [[String]] {
    let file = tokenFile(id)
    let aside = files.kind(of: file) == .absent ? [] : [["/bin/mv", file, file + ".old"]]
    return aside + [owner(["credential", "issue", id, "--token-out", file])]
  }

  func onCommline(_ agent: DoctorRecords.Agent, store: Store?) -> [DoctorCheck] {
    let name = agent.name
    let why = "the service could not be asked"
    guard let id = agent.principal else {
      return [
        .problem(
          "agent.principal", name, "apply did not finish making it",
          fix: setupCommand(["apply", "--plan", agent.plan]))
      ]
    }
    var checks: [DoctorCheck] = []
    let listed = store?.principals.first { Self.text($0["id"]) == id }
    if store == nil {
      checks.append(.notChecked("agent.principal", name, why))
    } else if let listed, listed["enabled"] != .bool(false) {
      checks.append(.ok("agent.principal", name, "principal"))
      let listening = listed["listening_since_ms"].map { $0 != .null } ?? false
      checks.append(
        .ok(
          "agent.reach", name,
          listening ? "a session is listening" : "no session is listening now"))
    } else {
      checks.append(
        .problem(
          "agent.principal", name,
          listed == nil ? "the store has no principal \(id)" : "its principal is disabled",
          fix: listed == nil ? [] : owner(["principal", "enable", id]),
          // Enabling revives no token, so a new one is issued where the agent reads it.
          then: listed == nil ? [] : newToken(for: id),
          look: listed == nil ? "set the agent up under a new name" : ""))
    }
    checks += tokenAndFiles(agent, id: id, serviceAnswers: store != nil)
    checks.append(rights(agent, store: store))
    if agent.answers.client == .codex { checks.append(codex(agent, principal: id)) }
    return checks
  }

  private func tokenAndFiles(_ agent: DoctorRecords.Agent, id: String, serviceAnswers: Bool)
    -> [DoctorCheck]
  {
    let name = agent.name
    let file = layout.storeFolder.appendingPathComponent("agents/\(id).token").path
    guard let found = access.access(of: file), files.kind(of: file) == .file else {
      return [
        .problem(
          "agent.token", name,
          "its token file is not there: \(file). An earlier token of the agent that is still live "
            + "stays valid",
          then: newToken(for: id))
      ]
    }
    var info = stat()
    guard found.isOwn, lstat(file, &info) == 0, info.st_mode & 0o077 == 0 else {
      return [
        .problem(
          "agent.token", name, "others can read its token file \(file)",
          fix: ["/bin/chmod", "600", file])
      ]
    }
    guard serviceAnswers else {
      return [.notChecked("agent.token", name, "the service could not be asked")]
    }
    let token: String
    do {
      token = String(decoding: try files.contents(of: file, limit: 4096), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let who = try ask("whoami", token: token)
      guard Self.text(who["principal_id"]) == id else {
        return [
          .problem(
            "agent.token", name,
            "its token is another agent's. An earlier token of this agent that is still live stays "
              + "valid",
            then: newToken(for: id))
        ]
      }
    } catch {
      return [
        .problem(
          "agent.token", name,
          "the service refuses its token: \(error). An earlier token of the agent that is still "
            + "live stays valid",
          then: newToken(for: id))
      ]
    }
    var checks: [DoctorCheck] = [.ok("agent.token", name, "token")]
    do {
      let client: AgentClient? = agent.answers.client == .claudeCode ? .claudeCode : nil
      let report = try AgentCheck(layout: layout, storeFolder: layout.storeFolder, connect: connect)
        .check(token: token, client: client)
      let show = ShellLine.of(
        [
          commlineProgram, "agent", "check", "--store", layout.storeFolder.path, "--token-file",
          file,
        ] + (client == nil ? [] : ["--client", "claude-code"]) + homeWords)
      checks.append(
        report.allSame
          ? .ok("agent.files", name, "its files")
          : .problem(
            "agent.files", name, "its instruction or command file is not as it was made",
            look: "see the difference with \(show)"))
    } catch {
      checks.append(
        .problem(
          "agent.files", name, "its files cannot be compared: \(error)",
          look: "see whether the service answers and the files are readable"))
    }
    return checks
  }

  /// Neither revoked nor past its end: what the service lets a reader use.
  private func isInForce(_ grant: [String: WireValue]) -> Bool {
    guard grant["revoked"] != .bool(true) else { return false }
    guard case .integer(let end)? = grant["expires_at_ms"] else { return true }
    return Double(end) > now.timeIntervalSince1970 * 1000
  }

  /// The grants and send rules its plan gave.
  private func rights(_ agent: DoctorRecords.Agent, store: Store?) -> DoctorCheck {
    let name = agent.name
    guard let store else {
      return .notChecked("agent.rights", name, "the service could not be asked")
    }
    let principals = Dictionary(
      agent.steps.compactMap { step -> (String, String)? in
        guard step.arguments.starts(with: ["agent", "add"]), let id = agent.applied.made[step.id]
        else { return nil }
        return (ApplyStoreSteps.value("--name", step.arguments), id)
      }, uniquingKeysWith: { first, _ in first })
    let me = "<principal:\(name)>"
    var missing: [String] = []
    var mend: [String] = []
    for step in agent.steps where step.arguments.starts(with: ["grant", "add"]) {
      let words = step.arguments
      guard ApplyStoreSteps.value("--reader-principal", words) == me else { continue }
      let family = ApplyStoreSteps.option("--target-family", words)
      let other = String(
        ApplyStoreSteps.value("--target-principal", words).dropFirst("<principal:".count)
          .dropLast())
      let target = family ?? principals[other] ?? ""
      let held = store.grants.contains {
        isInForce($0) && Self.text($0["reader_kind"]) == "principal"
          && Self.text($0["reader"]) == agent.principal
          && Self.text($0["target_kind"]) == (family == nil ? "principal" : "family")
          && Self.text($0["target"]) == target
      }
      if !held {
        missing.append("reading \(family ?? other)")
        mend = owner(
          ["grant", "add", "--reader-principal", agent.principal ?? ""]
            + (family.map { ["--target-family", $0] } ?? ["--target-principal", target]))
      }
    }
    for step in agent.steps where step.arguments.starts(with: ["rule", "add"]) {
      let words = step.arguments
      guard words.count > 3, words[2] == agent.group || words[3] == agent.group else { continue }
      let held = store.rules.contains {
        Self.text($0["from"]) == words[2] && Self.text($0["to"]) == words[3]
      }
      if !held {
        missing.append("sending from \(words[2]) to \(words[3])")
        mend = owner(["rule", "add", words[2], words[3]])
      }
    }
    return missing.isEmpty
      ? .ok("agent.rights", name, "rights")
      : .problem(
        "agent.rights", name, "a right of the plan is gone: \(missing.joined(separator: ", "))",
        fix: mend, look: missing.count > 1 ? "run doctor again after this; more are missing" : "")
  }
}
