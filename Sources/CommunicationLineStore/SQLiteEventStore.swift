import CommunicationLineApplication
import CommunicationLineDomain
import Foundation

/// Reads the events of the SQLite database a page at a time.
public final class SQLiteEventStore: EventStore {
  private let store: SQLiteStore

  public init(store: SQLiteStore) {
    self.store = store
  }

  public func scan(after position: Int64, limit: Int) throws -> EventScan {
    guard limit >= 1, limit < Int.max else { throw MessagingError.invalidPageLimit(limit) }
    return try store.database.transaction {
      // The head is the highest position ever given. `MAX(position)` would drop when the newest
      // message is deleted, and a reader could then be told it has caught up to a position that is
      // later given again.
      let head = try integer("SELECT seq FROM sqlite_sequence WHERE name = 'events'") ?? 0
      // `octet_length` reads the size from the record, not the body: a page of large bodies is
      // sized without loading them.
      let rows = try store.database.rows(
        """
        SELECT e.position, e.kind, e.recipient, d.acknowledged_at_ms,
               m.seq, m.id, m.mail_id, m.sender, p.family, m.subject, octet_length(m.body),
               m.created_at_ms
        FROM events e
        JOIN messages m ON m.seq = e.message_seq
        JOIN principals p ON p.id = m.sender
        LEFT JOIN deliveries d ON e.kind = 'acknowledged'
          AND d.message_seq = e.message_seq AND d.recipient = e.recipient
        WHERE e.position > ?1
        ORDER BY e.position LIMIT ?2
        """,
        [.integer(position), .integer(Int64(limit))])
      let recipients = try recipients(ofMessages: Set(rows.compactMap { Self.integer($0[4]) }))
      let events = try rows.map { try event(from: $0, recipients: recipients) }
      let through = rows.count == limit ? (events.last?.position ?? head) : max(head, position)
      return EventScan(head: head, events: events, through: through)
    }
  }

  public func bodies(ofMessages sequences: [Int64]) throws -> [Int64: String] {
    guard !sequences.isEmpty else { return [:] }
    let rows = try store.database.rows(
      "SELECT seq, body FROM messages WHERE seq IN (\(Self.placeholders(sequences.count)))",
      sequences.map { .integer($0) })
    var bodies: [Int64: String] = [:]
    for row in rows {
      guard case .integer(let sequence) = row[0], case .text(let body) = row[1] else {
        throw StoreError.invalidStoredIdentity("body of an event")
      }
      bodies[sequence] = body
    }
    return bodies
  }

  public func names(of principals: Set<PrincipalID>) throws -> [PrincipalID: PrincipalName] {
    guard !principals.isEmpty else { return [:] }
    let ids = principals.map(\.rawValue).sorted()
    let rows = try store.database.rows(
      """
      SELECT id, family, display_name, role FROM principals
      WHERE id IN (\(Self.placeholders(ids.count)))
      """,
      ids.map { .text($0) })
    var names: [PrincipalID: PrincipalName] = [:]
    for row in rows {
      guard case .text(let id) = row[0], case .text(let family) = row[1],
        case .text(let name) = row[2]
      else { throw StoreError.invalidStoredIdentity("principal of an event") }
      let role: String?
      switch row[3] {
      case .text(let label): role = label
      case .null: role = nil
      case .integer: throw StoreError.invalidStoredIdentity("role of principal \(id)")
      }
      names[PrincipalID(id)] = PrincipalName(family: family, name: name, role: role)
    }
    return names
  }

  // MARK: - Rows

  private func event(from row: [SQLiteValue], recipients: [Int64: [PrincipalID]]) throws
    -> StoredEvent
  {
    guard case .integer(let position) = row[0], case .text(let kind) = row[1],
      case .integer(let sequence) = row[4], case .text(let id) = row[5],
      case .text(let mailID) = row[6], case .text(let sender) = row[7],
      case .text(let family) = row[8], case .text(let subject) = row[9],
      case .integer(let bodyBytes) = row[10], case .integer(let created) = row[11],
      let size = Int(exactly: bodyBytes)
    else { throw StoreError.invalidStoredIdentity("event row") }
    let summary = EventMessageSummary(
      sequence: sequence, id: MessageID(id), mailID: MailID(stored: mailID),
      sender: PrincipalID(sender), family: family, recipients: recipients[sequence] ?? [],
      subject: subject, bodyBytes: size, createdAt: Self.date(milliseconds: created))
    switch (kind, row[2], row[3]) {
    case ("message", .null, _):
      return StoredEvent(position: position, kind: .message, message: summary)
    case ("acknowledged", .text(let recipient), .integer(let acknowledged)):
      return StoredEvent(
        position: position,
        kind: .acknowledged(
          recipient: PrincipalID(recipient), at: Self.date(milliseconds: acknowledged)),
        message: summary)
    case ("acknowledged", .text(let recipient), .null):
      // Retention deletes the deliveries of a message before the message: the acknowledgement time
      // is gone, the message is going. The caller drops an event without recipients.
      return StoredEvent(
        position: position,
        kind: .acknowledged(recipient: PrincipalID(recipient), at: summary.createdAt),
        message: summary)
    default:
      throw StoreError.invalidStoredIdentity("event \(position)")
    }
  }

  private func recipients(ofMessages sequences: Set<Int64>) throws -> [Int64: [PrincipalID]] {
    guard !sequences.isEmpty else { return [:] }
    let ordered = sequences.sorted()
    let rows = try store.database.rows(
      """
      SELECT message_seq, recipient FROM deliveries
      WHERE message_seq IN (\(Self.placeholders(ordered.count))) ORDER BY rowid
      """,
      ordered.map { .integer($0) })
    var recipients: [Int64: [PrincipalID]] = [:]
    for row in rows {
      guard case .integer(let sequence) = row[0], case .text(let recipient) = row[1] else {
        throw StoreError.invalidStoredIdentity("delivery of an event")
      }
      recipients[sequence, default: []].append(PrincipalID(recipient))
    }
    return recipients
  }

  private func integer(_ sql: String) throws -> Int64? {
    Self.integer(try store.database.rows(sql).first?.first)
  }

  private static func integer(_ value: SQLiteValue?) -> Int64? {
    if case .integer(let number)? = value { return number }
    return nil
  }

  private static func date(milliseconds: Int64) -> Date {
    Date(timeIntervalSince1970: Double(milliseconds) / 1000)
  }

  private static func placeholders(_ count: Int) -> String {
    (1...count).map { "?\($0)" }.joined(separator: ", ")
  }
}
