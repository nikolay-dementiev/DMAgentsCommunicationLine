import CommunicationLineWire
import Darwin
import Foundation

/// A step of the proof that did not hold. Neither text holds a token.
struct ProofFailure: Error {
  let step: String
  let reason: String
  /// What the service did, when the step failed because of a call to it.
  let cause: ServiceCause?

  init(step: String, reason: String, cause: ServiceCause? = nil) {
    self.step = step
    self.reason = reason
    self.cause = cause
  }
}

/// The proof of a migration: a ring in plan order. Every agent sends one message to the next and
/// the last to the first (a single agent to itself), each is read and acknowledged by its
/// recipient, and the files are what they must be. It uses the token files the migration wrote, through the running service.
struct MigrationProof {
  static let readTokens = "token files"
  static let agentsSend = "agents send to the next"
  static let agentsReceive = "agents read and acknowledge"
  static let listing = "listing"
  static let files = "files"

  private static let subject = "commline migration check"

  let layout: HostLayout
  let service: any ServiceConnection
  let family: String
  let stop: any StopRequests

  private struct Sent {
    let id: String
    let from: CreatedAgent
    let to: CreatedAgent
  }

  private static func body(from: CreatedAgent, to: CreatedAgent) -> String {
    "Migration check: \(from.name) to \(to.name). The recipient acknowledges it at once."
  }

  func run(_ agents: [CreatedAgent], planned: Int, ownerToken: String) throws
    -> FamilyMigrationCounts
  {
    var tokens: [String: String] = [:]
    for agent in agents { tokens[agent.principalID] = try token(of: agent) }

    let next = Array(agents.dropFirst()) + Array(agents.prefix(1))
    let sent = try zip(agents, next).map {
      try send(from: $0, to: $1, tokens: tokens, step: Self.agentsSend)
    }
    var acknowledged = 0
    for message in sent {
      acknowledged += try receive(
        [message], by: message.to, tokens: tokens, step: Self.agentsReceive)
    }
    let state = try checkListing(of: agents, ownerToken: ownerToken)
    try checkFiles(of: agents, tokens: Array(tokens.values) + [ownerToken])
    return FamilyMigrationCounts(
      agentsPlanned: planned, agentsCreated: agents.count, agentsEnabled: state.enabled,
      messagesSent: sent.count, messagesAcknowledged: acknowledged, pendingAtEnd: state.pending)
  }

  // MARK: - Mail

  private func send(from: CreatedAgent, to: CreatedAgent, tokens: [String: String], step: String)
    throws -> Sent
  {
    let result = try call(
      tokens[from.principalID] ?? "", "send",
      [
        "to": .array([.string(to.principalID)]), "subject": .string(Self.subject),
        "body": .string(Self.body(from: from, to: to)),
      ], step: step)
    guard case .object(let fields) = result, case .string(let id)? = fields["id"] else {
      throw ProofFailure(step: step, reason: "send answered without a message id")
    }
    return Sent(id: id, from: from, to: to)
  }

  /// Each message must be in the inbox of `agent`, readable with the text that was sent, and gone
  /// from the inbox once acknowledged. Returns how many were acknowledged.
  private func receive(
    _ messages: [Sent], by agent: CreatedAgent, tokens: [String: String], step: String
  ) throws -> Int {
    let token = tokens[agent.principalID] ?? ""
    let waiting = try inboxIDs(token, step: step)
    var acknowledged = 0
    for message in messages {
      guard waiting.contains(message.id) else {
        throw ProofFailure(
          step: step, reason: "message \(message.id) is not in the inbox of \(agent.name)")
      }
      let read = try call(token, "read", ["id": .string(message.id)], step: step)
      guard case .object(let fields) = read, fields["subject"] == .string(Self.subject),
        fields["body"] == .string(Self.body(from: message.from, to: message.to)),
        fields["sender"] == .string(message.from.principalID)
      else {
        throw ProofFailure(
          step: step, reason: "message \(message.id) was read with other content than sent")
      }
      _ = try call(token, "acknowledge", ["id": .string(message.id)], step: step)
      acknowledged += 1
    }
    let left = try inboxIDs(token, step: step)
    if let stuck = messages.first(where: { left.contains($0.id) }) {
      throw ProofFailure(
        step: step, reason: "message \(stuck.id) is still in the inbox of \(agent.name)")
    }
    return acknowledged
  }

  private func inboxIDs(_ token: String, step: String) throws -> [String] {
    var ids: [String] = []
    var after: Int64?
    repeat {
      let result = try call(
        token, "inbox", after.map { ["after": .integer($0)] } ?? [:], step: step)
      guard case .object(let fields) = result, case .array(let entries)? = fields["entries"] else {
        throw ProofFailure(step: step, reason: "inbox answered with an unexpected shape")
      }
      for case .object(let entry) in entries {
        if case .string(let id)? = entry["id"] { ids.append(id) }
      }
      if case .integer(let next)? = fields["next"] { after = next } else { after = nil }
    } while after != nil
    return ids
  }

  // MARK: - State

  /// The created agents are all listed and enabled with nothing pending, and no other principal of
  /// the family is enabled. A disabled principal of an earlier run is listed too and is left out.
  private func checkListing(of agents: [CreatedAgent], ownerToken: String) throws
    -> (enabled: Int, pending: Int)
  {
    let result = try call(
      ownerToken, "principal.list", ["family": .string(family)], step: Self.listing)
    guard case .object(let fields) = result, case .array(let items)? = fields["principals"] else {
      throw ProofFailure(step: Self.listing, reason: "principal.list answered with another shape")
    }
    let created = Set(agents.map(\.principalID))
    var seen: Set<String> = []
    var enabled = 0
    var pending = 0
    for item in items {
      guard case .object(let entry) = item, case .string(let id)? = entry["id"],
        case .bool(let isEnabled)? = entry["enabled"]
      else {
        throw ProofFailure(step: Self.listing, reason: "a principal entry has another shape")
      }
      guard created.contains(id) else {
        guard !isEnabled else {
          throw ProofFailure(
            step: Self.listing, reason: "the family has another enabled principal, \(id)")
        }
        continue
      }
      guard case .integer(let count)? = entry["pending"] else {
        throw ProofFailure(step: Self.listing, reason: "\(id) has no pending count")
      }
      seen.insert(id)
      if isEnabled { enabled += 1 }
      pending += Int(count)
    }
    guard seen == created else {
      throw ProofFailure(step: Self.listing, reason: "not every created agent is listed")
    }
    guard enabled == agents.count else {
      throw ProofFailure(step: Self.listing, reason: "not every principal is enabled")
    }
    guard pending == 0 else {
      throw ProofFailure(step: Self.listing, reason: "\(pending) deliveries are still pending")
    }
    return (enabled, pending)
  }

  // MARK: - Files

  private func checkFiles(of agents: [CreatedAgent], tokens: [String]) throws {
    let manifest = agents.contains { $0.commandFile != nil } ? try readManifest() : []
    for agent in agents {
      try requirePrivate(agent.tokenFile)
      try requirePrivate(agent.instructionFile)
      try requireNoToken(in: agent.instructionFile, tokens: tokens)
      guard let command = agent.commandFile else {
        let expected = AgentSetup.commandFile(named: agent.name, in: layout)
        if AgentSetup.isTaken(expected) {
          throw ProofFailure(
            step: Self.files, reason: "\(agent.name) has no client but \(expected.path) exists")
        }
        continue
      }
      try requirePrivate(command)
      try requireNoToken(in: command, tokens: tokens)
      guard manifest.contains(command) else {
        throw ProofFailure(step: Self.files, reason: "\(command) is not in the install manifest")
      }
    }
  }

  private func readManifest() throws -> [String] {
    do { return try Manifest.read(from: layout.manifestURL).files } catch {
      throw ProofFailure(step: Self.files, reason: "the install manifest cannot be read: \(error)")
    }
  }

  private func requirePrivate(_ path: String) throws {
    var status = stat()
    guard lstat(path, &status) == 0 else {
      throw ProofFailure(step: Self.files, reason: "\(path) does not exist")
    }
    guard status.st_mode & 0o777 == 0o600 else {
      throw ProofFailure(
        step: Self.files,
        reason: "\(path) has mode \(String(status.st_mode & 0o777, radix: 8)), not 600")
    }
  }

  private func requireNoToken(in path: String, tokens: [String]) throws {
    let text: String
    do { text = try String(contentsOfFile: path, encoding: .utf8) } catch {
      throw ProofFailure(
        step: Self.files, reason: "\(path) cannot be read: \(error.localizedDescription)")
    }
    if tokens.contains(where: { !$0.isEmpty && text.contains($0) }) {
      throw ProofFailure(step: Self.files, reason: "\(path) holds a token")
    }
  }

  // MARK: - Service

  private func token(of agent: CreatedAgent) throws -> String {
    let text: String
    do { text = try String(contentsOfFile: agent.tokenFile, encoding: .utf8) } catch {
      throw ProofFailure(
        step: Self.readTokens,
        reason: "\(agent.tokenFile) cannot be read: \(error.localizedDescription)")
    }
    let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !token.isEmpty else {
      throw ProofFailure(step: Self.readTokens, reason: "\(agent.tokenFile) is empty")
    }
    return token
  }

  /// A stopped proof ends as a failed one: the principals stay and the step is named.
  private func stopIfAsked(before operation: String, step: String) throws {
    let signal: String?
    do { signal = try stop.pending() } catch {
      throw ProofFailure(step: step, reason: "\(error)")
    }
    if let signal {
      throw ProofFailure(step: step, reason: "interrupted by \(signal) before \(operation)")
    }
  }

  private func call(
    _ token: String, _ operation: String, _ arguments: [String: WireValue], step: String
  ) throws -> WireValue {
    try stopIfAsked(before: operation, step: step)
    let response: WireResponse
    do {
      response = try service.exchange(
        WireRequest(token: token, operation: operation, arguments: arguments))
    } catch {
      throw ProofFailure(
        step: step, reason: "\(operation) failed: \(error)",
        cause: ServiceCause.of(connectionError: error))
    }
    if let failure = response.failure {
      throw ProofFailure(
        step: step,
        reason: "\(operation) was refused: \(failure.code.rawValue): \(failure.message)",
        cause: .refused(code: failure.code.rawValue, message: failure.message))
    }
    return response.result ?? .object([:])
  }
}
