import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineWire
import Foundation

/// How domain values look on the wire. Instants are whole milliseconds since 1970.
enum WireMapping {
  static func milliseconds(_ date: Date) -> WireValue {
    .integer(Int64((date.timeIntervalSince1970 * 1000).rounded()))
  }

  static func principal(_ principal: Principal) -> WireValue {
    .object([
      "id": .string(principal.id.rawValue), "family": .string(principal.family),
      "role": principal.role.map(WireValue.string) ?? .null, "name": .string(principal.displayName),
      "enabled": .bool(principal.isEnabled),
    ])
  }

  /// The document of `whoami`, version 1: one shape for every kind of caller, with null where a
  /// part does not apply. See docs/agent-documents.md.
  static func caller(_ described: CallerDescription) -> WireValue {
    let principal = described.principal
    var rights: [String: WireValue] = [
      "operations": .array(Operation.names(for: described.kind).map { .string($0) }),
      "send_to_families": .null, "read_grants": .null,
    ]
    if let effective = described.rights {
      rights["send_to_families"] = .array(effective.canSendToFamilies.sorted().map { .string($0) })
      rights["read_grants"] = .array(
        effective.readGrants.sorted { sortKey($0) < sortKey($1) }.map(readGrant))
    }
    return .object([
      "version": .integer(1), "kind": .string(described.kind.rawValue),
      "principal_id": principal.map { .string($0.id.rawValue) } ?? .null,
      "family": principal.map { .string($0.family) } ?? .null,
      "role": principal?.role.map(WireValue.string) ?? .null,
      "name": principal.map { .string($0.displayName) } ?? .null,
      "listening_since_ms": described.listeningSince.map(milliseconds) ?? .null,
      "pending": described.pending.map { .integer(Int64($0)) } ?? .null,
      "rights": .object(rights),
    ])
  }

  /// Orders grants by what they open, then by expiry (no expiry last), so the document is the same on
  /// every read.
  private static func sortKey(_ grant: ReadGrant) -> (String, String, Int64) {
    let expiry = grant.expiresAt.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
    switch grant.target {
    case .principal(let id): return ("principal", id.rawValue, expiry ?? .max)
    case .family(let name): return ("family", name, expiry ?? .max)
    case .global: return ("global", "", expiry ?? .max)
    }
  }

  /// A grant as the caller it names sees it: what it opens and until when, never who holds it.
  private static func readGrant(_ grant: ReadGrant) -> WireValue {
    let target: (String, WireValue)
    switch grant.target {
    case .principal(let id): target = ("principal", .string(id.rawValue))
    case .family(let name): target = ("family", .string(name))
    case .global: target = ("global", .null)
    }
    return .object([
      "target_kind": .string(target.0), "target": target.1,
      "expires_at_ms": grant.expiresAt.map(milliseconds) ?? .null,
    ])
  }

  static func listing(_ listing: PrincipalListing) -> WireValue {
    let principal = listing.principal
    return .object([
      "id": .string(principal.id.rawValue), "family": .string(principal.family),
      "role": principal.role.map(WireValue.string) ?? .null, "name": .string(principal.displayName),
      "enabled": .bool(principal.isEnabled), "pending": .integer(Int64(listing.pending)),
      "listening_since_ms": listing.listeningSince.map(milliseconds) ?? .null,
      "reach": .string(listing.reach.rawValue),
      "session": listing.session.map(session) ?? .null,
    ])
  }

  private static func session(_ session: SessionSummary) -> WireValue {
    .object([
      "client": .string(session.client),
      "session_id": session.sessionID.map(WireValue.string) ?? .null,
      "state": .string(session.state.rawValue), "turn": .string(session.turn.rawValue),
      "reported_at_ms": milliseconds(session.reportedAt),
    ])
  }

  /// The version of the documents of `send`, `inbox`, `read` and `wait`, see docs/agent-documents.md.
  static let agentDocumentVersion: Int64 = 1

  static func sent(_ sent: SentMessage) -> WireValue {
    .object([
      "version": .integer(agentDocumentVersion), "id": .string(sent.id.rawValue),
      "mail_id": .string(sent.mailID.rawValue),
    ])
  }

  static func outcome(_ outcome: String) -> WireValue {
    .object(["version": .integer(agentDocumentVersion), "outcome": .string(outcome)])
  }

  static func inboxPage(_ page: InboxPage) -> WireValue {
    .object([
      "version": .integer(agentDocumentVersion),
      "entries": .array(
        page.entries.map { entry in
          .object([
            "id": .string(entry.messageID.rawValue), "mail_id": .string(entry.mailID.rawValue),
            "sender": .string(entry.sender.rawValue),
            "subject": .string(entry.subject), "created_at_ms": milliseconds(entry.createdAt),
          ])
        }),
      "next": page.next.map { .integer($0.sequence) } ?? .null,
    ])
  }

  static func message(_ message: StoredMessage) -> WireValue {
    var fields = messageFields(message)
    fields["version"] = .integer(agentDocumentVersion)
    return .object(fields)
  }

  /// The fields of `read`, without its version.
  private static func messageFields(_ message: StoredMessage) -> [String: WireValue] {
    [
      "id": .string(message.id.rawValue),
      "mail_id": .string(message.mailID.rawValue), "sender": .string(message.sender.rawValue),
      "family": .string(message.family),
      "recipients": .array(message.recipients.map { .string($0.rawValue) }),
      "subject": .string(message.subject), "body": .string(message.body),
      "created_at_ms": milliseconds(message.createdAt),
    ]
  }

  /// A page of events. Each event is one line of the `events` command, without its `version`.
  static func eventPage(_ page: EventPage) -> WireValue {
    .object([
      "version": .integer(agentDocumentVersion),
      "events": .array(page.events.map { event($0, names: page.names) }),
      "through": .integer(page.through), "head": .integer(page.head),
    ])
  }

  private static func event(_ event: ReadableEvent, names: [PrincipalID: PrincipalName])
    -> WireValue
  {
    var fields: [String: WireValue] = ["position": .integer(event.position)]
    let involved: [PrincipalID]
    switch event.content {
    case .message(let message):
      fields["type"] = .string("message")
      fields["message"] = .object(messageFields(message))
      involved = [message.sender] + message.recipients
    case .acknowledged(let recipient, let at, let message):
      fields["type"] = .string("acknowledged")
      fields["message_id"] = .string(message.id.rawValue)
      fields["mail_id"] = .string(message.mailID.rawValue)
      fields["sender"] = .string(message.sender.rawValue)
      fields["recipient"] = .string(recipient.rawValue)
      fields["acknowledged_at_ms"] = milliseconds(at)
      involved = [message.sender, recipient]
    }
    var named: [String: WireValue] = [:]
    for id in involved {
      guard let name = names[id] else { continue }
      named[id.rawValue] = .object([
        "family": .string(name.family), "name": .string(name.name),
        "role": name.role.map(WireValue.string) ?? .null,
      ])
    }
    fields["names"] = .object(named)
    return .object(fields)
  }

  static func startRule(_ rule: StartRule) -> WireValue {
    let (sourceKind, source): (String, String)
    switch rule.source {
    case .principal(let id): (sourceKind, source) = ("principal", id.rawValue)
    case .family(let name): (sourceKind, source) = ("family", name)
    }
    func milliseconds(_ date: Date) -> WireValue {
      .integer(Int64((date.timeIntervalSince1970 * 1000).rounded()))
    }
    return .object([
      "id": .integer(rule.id), "agent": .string(rule.agent.rawValue),
      "source_kind": .string(sourceKind), "source": .string(source),
      "kind": .string(rule.kind.rawValue), "created_at_ms": milliseconds(rule.createdAt),
      "revoked_at_ms": rule.revokedAt.map(milliseconds) ?? .null,
    ])
  }

  static func waitingPage(_ page: WaitingPage) -> WireValue {
    let next: WireValue =
      page.next.map { .string("\($0.oldestAtMilliseconds):\($0.agent.rawValue)") } ?? .null
    return .object(["agents": .array(page.agents.map(waitingAgent)), "next": next])
  }

  private static func waitingAgent(_ agent: WaitingAgent) -> WireValue {
    let kinds: [WireValue] = agent.kinds.map { .string($0.rawValue) }
    let oldest = Int64((agent.oldestAt.timeIntervalSince1970 * 1000).rounded())
    return .object([
      "principal": .string(agent.principal.rawValue), "kinds": .array(kinds),
      "count": .integer(Int64(agent.count)), "oldest_at_ms": .integer(oldest),
    ])
  }

  static func startPage(_ page: StartPage) -> WireValue {
    .object([
      "starts": .array(page.starts.map(startRecord)),
      "next": page.next.map { .integer($0) } ?? .null,
    ])
  }

  private static func startRecord(_ start: StartRecord) -> WireValue {
    func number(_ value: Int?) -> WireValue { value.map { .integer(Int64($0)) } ?? .null }
    func time(_ date: Date?) -> WireValue {
      date.map { .integer(Int64(($0.timeIntervalSince1970 * 1000).rounded())) } ?? .null
    }
    return .object([
      "start": .integer(start.id), "agent": .string(start.agent.rawValue),
      "kind": .string(start.kind.rawValue), "warmth": .string(start.warmth.rawValue),
      "reserved_cents": number(start.reservedCents), "used_cents": number(start.usedCents),
      "letters": number(start.letters), "reserved_at_ms": time(start.reservedAt),
      "posted_at_ms": time(start.postedAt), "activity_at_ms": time(start.activityAt),
      "ended_at_ms": time(start.endedAt),
      "outcome": start.outcome.map { .string($0.rawValue) } ?? .null, "left": number(start.left),
      "left_oldest_at_ms": start.leftOldestAt.map(milliseconds) ?? .null,
    ])
  }

  /// A refusal has `reason`; a reservation has none.
  static func startAnswer(_ answer: StartAnswer) -> WireValue {
    switch answer {
    case .admitted(let start):
      return .object([
        "start": .integer(start.start), "letters": .integer(Int64(start.letters)),
        "warmth": .string(start.warmth.rawValue),
        "reserved_cents": .integer(Int64(start.reservedCents)),
      ])
    case .refused(let block):
      let retry = block.retryAt.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
      var fields: [String: WireValue] = [
        "reason": .string(block.reason.rawValue),
        "retry_at_ms": retry.map { .integer($0) } ?? .null,
      ]
      if let start = block.openStart { fields["start"] = .integer(start) }
      return .object(fields)
    }
  }

  static func grant(_ stored: StoredReadGrant) -> WireValue {
    let reader: (String, String)
    switch stored.grant.reader {
    case .principal(let id): reader = ("principal", id.rawValue)
    case .family(let name): reader = ("family", name)
    }
    let target: (String, WireValue)
    switch stored.grant.target {
    case .principal(let id): target = ("principal", .string(id.rawValue))
    case .family(let name): target = ("family", .string(name))
    case .global: target = ("global", .null)
    }
    return .object([
      "id": .integer(stored.id), "reader_kind": .string(reader.0), "reader": .string(reader.1),
      "target_kind": .string(target.0), "target": target.1,
      "expires_at_ms": stored.grant.expiresAt.map(milliseconds) ?? .null,
      "revoked": .bool(stored.grant.isRevoked),
    ])
  }

  static func rule(_ rule: SendRule) -> WireValue {
    .object(["from": .string(rule.fromFamily), "to": .string(rule.toFamily)])
  }

  /// The document of `setting.list`, version 1. See docs/settings.md.
  static func settingList(_ entries: [SettingListEntry]) -> WireValue {
    .object(["version": .integer(1), "settings": .array(entries.map(settingEntry))])
  }

  /// The document of `setting.audit`, version 1. `next` is always present: a cursor or null.
  static func settingAuditPage(_ page: SettingAuditPage) -> WireValue {
    .object([
      "version": .integer(1),
      "records": .array(
        page.entries.map { entry in
          let record = entry.record
          return .object([
            "id": .integer(entry.id), "at_ms": milliseconds(record.at),
            "actor": .string(record.actor), "key": .string(record.address.key),
            "scope": .string(record.address.scope.rawValue),
            "subject": record.address.subject.map { .string($0) } ?? .null,
            "old_value": record.oldValue.map(settingValue) ?? .null,
            "new_value": settingValue(record.newValue),
          ])
        }),
      "next": page.next.map { .integer($0) } ?? .null,
    ])
  }

  private static func settingEntry(_ entry: SettingListEntry) -> WireValue {
    let definition = entry.definition
    return .object([
      "key": .string(definition.key), "type": .string(definition.type.rawValue),
      "unit": definition.unit.map { .string($0) } ?? .null,
      "default": settingValue(definition.defaultValue),
      "minimum": definition.range?.minimum.map { .integer($0) } ?? .null,
      "maximum": definition.range?.maximum.map { .integer($0) } ?? .null,
      "allowed_values": definition.allowedValues.map { .array($0.map { .string($0) }) } ?? .null,
      "scopes": .array(definition.scopes.map(\.rawValue).sorted().map { .string($0) }),
      "description": .string(definition.description),
      "value": settingValue(entry.value), "source": .string(entry.source.rawValue),
      "stored": entry.stored.map { .array($0.map(storedRow)) } ?? .null,
    ])
  }

  private static func storedRow(_ row: StoredSettingRow) -> WireValue {
    .object([
      "scope": .string(row.scope.rawValue), "subject": row.subject.map { .string($0) } ?? .null,
      "value": settingValue(row.value),
    ])
  }

  static func settingValue(_ value: SettingValue) -> WireValue {
    switch value {
    case .integer(let number): return .integer(number)
    case .boolean(let flag): return .bool(flag)
    case .text(let text): return .string(text)
    }
  }

  static func settingValue(from wire: WireValue?) throws -> SettingValue {
    switch wire {
    case .integer(let number)?: return .integer(number)
    case .bool(let flag)?: return .boolean(flag)
    case .string(let text)?: return .text(text)
    default: throw RequestError.badRequest("argument value must be an integer, bool or string")
    }
  }

  static func activity(_ record: ActivityRecord) -> WireValue {
    let actor: String
    switch record.actor {
    case .owner: actor = "owner"
    case .observer: actor = "observer"
    case .starter: actor = "starter"
    case .unauthenticated: actor = "unauthenticated"
    case .principal(let id): actor = "principal:" + id.rawValue
    }
    return .object([
      "id": .integer(record.id), "at_ms": milliseconds(record.at), "actor": .string(actor),
      "operation": .string(record.operation), "outcome": .string(record.outcome),
      "targets": .array(record.targets.map { .string($0) }),
    ])
  }

  /// The version of the health document, described in docs/health.md. Within a version fields are
  /// only added; renaming, removing or retyping one needs the next version.
  static let healthDocumentVersion: Int64 = 1

  static func health(_ report: HealthReport) -> WireValue {
    .object([
      "version": .integer(healthDocumentVersion),
      "started_at_ms": milliseconds(report.startedAt),
      "pending": .array(
        report.pending.map {
          .object(["principal": .string($0.principal.rawValue), "count": .integer(Int64($0.count))])
        }),
      "not_listening_with_pending": .integer(Int64(report.notListeningWithPending)),
      "not_reachable_with_pending": .integer(Int64(report.notReachableWithPending)),
      "overdue_count": .integer(Int64(report.overdueCount)),
      "overdue": .array(
        report.overdue.map {
          .object([
            "message": .string($0.message.rawValue), "recipient": .string($0.recipient.rawValue),
            "age_seconds": .integer(Int64($0.age)),
          ])
        }),
      "storage": .object([
        "used_bytes": .integer(report.storage.usedBytes),
        "budget_bytes": .integer(report.storage.budgetBytes),
        "warning_percent": .integer(Int64(report.storage.warningPercent)),
        "refusal_percent": .integer(Int64(report.storage.refusalPercent)),
      ]),
      "principals": .array(report.principals.map(listing)),
      "warnings": .array(report.warnings.map { .string($0.rawValue) }),
      "last_cleanup": report.lastCleanup.map(cleanup) ?? .null,
    ])
  }

  private static func cleanup(_ report: CleanupReport) -> WireValue {
    var fields: [String: WireValue] = ["at_ms": milliseconds(report.at)]
    switch report.outcome {
    case .success(let result):
      fields["ok"] = .bool(true)
      fields["deliveries"] = .integer(Int64(result.deliveries))
      fields["messages"] = .integer(Int64(result.messages))
      fields["activity"] = .integer(Int64(result.activity))
    case .failure:
      // The reason went to the service's own log; the report says only that the run failed.
      fields["ok"] = .bool(false)
    }
    return .object(fields)
  }
}
