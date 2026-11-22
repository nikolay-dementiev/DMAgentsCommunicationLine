import CommunicationLineWire

/// What a finished migration counts. Every number is counted from an answer of the service, not
/// worked out from the plan.
public struct FamilyMigrationCounts: Equatable, Sendable {
  public let agentsPlanned: Int
  public let agentsCreated: Int
  public let agentsEnabled: Int
  public let messagesSent: Int
  public let messagesAcknowledged: Int
  public let pendingAtEnd: Int

  public init(
    agentsPlanned: Int, agentsCreated: Int, agentsEnabled: Int, messagesSent: Int,
    messagesAcknowledged: Int, pendingAtEnd: Int
  ) {
    self.agentsPlanned = agentsPlanned
    self.agentsCreated = agentsCreated
    self.agentsEnabled = agentsEnabled
    self.messagesSent = messagesSent
    self.messagesAcknowledged = messagesAcknowledged
    self.pendingAtEnd = pendingAtEnd
  }
}

/// The report of a migration, in text and as a JSON document. The document is a contract: tooling
/// outside this repository reads it by field name. Within version 1 fields are only added.
public struct FamilyMigrationReport: Equatable, Sendable {
  public static let documentVersion: Int64 = 1

  public let family: String
  /// The head first, then the others in the order of the plan file.
  public let agents: [CreatedAgent]
  public let counts: FamilyMigrationCounts

  public init(family: String, agents: [CreatedAgent], counts: FamilyMigrationCounts) {
    self.family = family
    self.agents = agents
    self.counts = counts
  }

  public var jsonValue: WireValue {
    .object([
      "version": .integer(Self.documentVersion),
      "family": .string(family),
      "agents": .array(
        agents.map { agent in
          .object([
            "name": .string(agent.name), "role": .string(agent.role),
            "principal_id": .string(agent.principalID), "token_file": .string(agent.tokenFile),
            "instruction_file": .string(agent.instructionFile),
            "command_file": agent.commandFile.map { .string($0) } ?? .null,
          ])
        }),
      "counts": .object([
        "agents_planned": .integer(Int64(counts.agentsPlanned)),
        "agents_created": .integer(Int64(counts.agentsCreated)),
        "agents_enabled": .integer(Int64(counts.agentsEnabled)),
        "messages_sent": .integer(Int64(counts.messagesSent)),
        "messages_acknowledged": .integer(Int64(counts.messagesAcknowledged)),
        "pending_at_end": .integer(Int64(counts.pendingAtEnd)),
      ]),
    ])
  }

  public var textLines: [String] {
    var lines = ["family: \(family)"]
    for agent in agents {
      lines.append("\(agent.role) \(agent.name): principal \(agent.principalID)")
      lines.append("  token file: \(agent.tokenFile)")
      lines.append("  instructions: \(agent.instructionFile)")
      if let command = agent.commandFile { lines.append("  command: \(command)") }
    }
    lines.append(
      "counts: planned \(counts.agentsPlanned), created \(counts.agentsCreated), "
        + "enabled \(counts.agentsEnabled), messages sent \(counts.messagesSent), "
        + "acknowledged \(counts.messagesAcknowledged), pending at end \(counts.pendingAtEnd)")
    return lines
  }
}
