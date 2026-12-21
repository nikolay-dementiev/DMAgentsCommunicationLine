import AgentMailAdapters
import AgentMailFileChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import Foundation

public struct Finding: Equatable, Sendable {
  public let kind: String
  public let mailID: String
  /// The recipient whose copy is missing or suspect.
  public let agent: String
  public let detail: String
}

public struct AgentDegradation: Equatable, Sendable {
  public let agent: String
  public let reason: String
}

public struct ReconciliationReport: Equatable, Sendable {
  public let findings: [Finding]
  public let degraded: [AgentDegradation]
}

/// Compares the two copies of every message that was sent on both channels. A message whose
/// route was `dual` must exist in the file mailbox and, for the recipient, on commline (waiting,
/// or already handled according to the recipient's ledger). Anything else is a finding, never
/// something to hide.
public struct Reconciler: Sendable {
  private let runner: any ProcessRunner
  private let timeout: Duration
  private let viewDocument: @Sendable (MasterFile, String) throws -> Data

  public init(
    runner: any ProcessRunner, timeout: Duration,
    viewDocument: @escaping @Sendable (MasterFile, String) throws -> Data = {
      try $0.viewDocument(for: $1)
    }
  ) {
    self.runner = runner
    self.timeout = timeout
    self.viewDocument = viewDocument
  }

  public func reconcile(master: MasterFile, family: String) async -> ReconciliationReport {
    let members = master.agents.values.filter { $0.family == family }.sorted { $0.name < $1.name }
    var degraded: [AgentDegradation] = []
    var findings: [Finding] = []

    var fileEntries: [MailboxEntry] = []
    for path in Set(members.compactMap { $0.file?.mailbox }).sorted() {
      do {
        guard try NoFollow.exists(path) else {
          degraded.append(AgentDegradation(agent: "mailbox", reason: "\(path) does not exist"))
          continue
        }
        fileEntries += MailboxParser.parse(try NoFollow.readString(path))
      } catch {
        degraded.append(AgentDegradation(agent: "mailbox", reason: "\(path): \(error)"))
      }
    }
    // The sender as a recipient's facade names it: a Mail-Id alone is not a message.
    let everyone = members.map {
      Peer(name: $0.name, role: $0.file?.role, principalID: $0.commline?.principalID, mode: $0.mode)
    }
    // A Mail-Id belongs to its sender, so an entry of one sender is not the copy of another's.
    let inMailbox = Set(
      fileEntries.compactMap { entry -> ItemKey? in
        guard let id = entry.mailID?.lowercased() else { return nil }
        return ItemKey(mailID: id, sender: entry.keySender(peers: everyone))
      })

    var pending: [String: [ChannelCopy]] = [:]
    var ledgers: [String: LedgerSnapshot] = [:]
    var unreadableLedgers: Set<String> = []
    for agent in members {
      guard agent.commline != nil else { continue }
      let complaints = Complaints()
      let stack: ChannelStack
      do {
        stack = try makeStack(for: agent.name, master: master, complaints: complaints)
      } catch {
        degraded.append(
          AgentDegradation(agent: agent.name, reason: "settings: \(error)\(complaints.suffix)"))
        continue
      }
      let snapshot = stack.ledger.snapshot()
      if let reason = snapshot.unreadableReason {
        degraded.append(AgentDegradation(agent: agent.name, reason: "ledger: \(reason)"))
        unreadableLedgers.insert(agent.name)
      } else if snapshot.unreadableLines > 0 {
        degraded.append(
          AgentDegradation(
            agent: agent.name, reason: "ledger: \(snapshot.unreadableLines) unreadable lines"))
        unreadableLedgers.insert(agent.name)
      }
      ledgers[agent.name] = snapshot
      do {
        pending[agent.name] = try await stack.commline?.pending() ?? []
      } catch {
        degraded.append(
          AgentDegradation(
            agent: agent.name, reason: "commline: \(error)\(complaints.suffix)"))
      }
    }

    for entry in fileEntries where entry.route == "dual" {
      guard let id = entry.mailID?.lowercased(), let role = entry.header?.to,
        let recipient = members.first(where: { $0.file?.role == role })
      else { continue }
      guard recipient.commline != nil else {
        findings.append(
          Finding(
            kind: "missing_commline_copy", mailID: id, agent: recipient.name,
            detail: "the recipient has no commline channel"))
        continue
      }
      // Degraded above: nothing can be said about a channel or ledger that could not be read.
      guard let waiting = pending[recipient.name], !unreadableLedgers.contains(recipient.name)
      else { continue }
      let sender = entry.keySender(peers: everyone)
      let handled = ledgers[recipient.name]?.contains(ItemKey(mailID: id, sender: sender)) == true
      if !waiting.contains(where: { $0.key.value == id && $0.key.sender == sender }) && !handled {
        findings.append(
          Finding(
            kind: "missing_commline_copy", mailID: id, agent: recipient.name,
            detail: "no waiting copy on commline and no handled record in the ledger"))
      }
    }

    for recipient in members {
      for copy in pending[recipient.name] ?? [] where !copy.key.isPositional {
        let id = copy.key.value
        guard !inMailbox.contains(ItemKey(mailID: id, sender: copy.from)),
          let sender = members.first(where: { $0.name == copy.from })
        else { continue }
        let record: OutboxRecord?
        do {
          record = try JSONOutbox(directory: "\(sender.stateDir)/outbox").load(mailID: id)
        } catch {
          degraded.append(
            AgentDegradation(agent: sender.name, reason: "outbox record \(id): \(error)"))
          continue
        }
        guard record?.route == .dual else { continue }
        findings.append(
          Finding(
            kind: "missing_file_copy", mailID: id, agent: recipient.name,
            detail: "the sender's outbox says dual, but the mailbox has no entry"))
      }
    }
    return ReconciliationReport(
      findings: findings.sorted { ($0.mailID, $0.kind) < ($1.mailID, $1.kind) }, degraded: degraded)
  }

  private func makeStack(for name: String, master: MasterFile, complaints: Complaints) throws
    -> ChannelStack
  {
    let document = try viewDocument(master, name)
    let settings = try AgentSettings.parse(document)
    return ChannelSetBuilder(
      runner: runner, timeout: timeout, complain: { complaints.add($0) }
    )
    .build(settings: settings, events: NoEvents(), routeOverride: nil)
  }
}
