import CommunicationLineApplication
import CommunicationLineDomain
import Foundation

/// Stores the rights to start in the SQLite database.
public final class SQLiteStartRuleStore: StartRuleStore {
  private let store: SQLiteStore

  public init(store: SQLiteStore) {
    self.store = store
  }

  public func add(agent: PrincipalID, source: StartSource, kind: StartKind, at instant: Date) throws
    -> Int64
  {
    let (sourceKind, name) = Self.columns(of: source)
    let created = try StoreTime.milliseconds(of: instant)
    let key: [SQLiteValue] = [
      .text(agent.rawValue), .text(sourceKind), .text(name), .text(kind.rawValue),
    ]
    // One transaction: no letter is stored between the reading of the boundary and the row.
    return try store.database.transaction {
      var named = [agent]
      if case .principal(let id) = source { named.append(id) }
      for id in named {
        let enabled = try store.database.rows(
          "SELECT 1 FROM principals WHERE id = ?1 AND enabled = 1", [.text(id.rawValue)])
        guard !enabled.isEmpty else { throw IdentityError.principalDisabled }
      }
      let live = try store.database.rows(
        """
        SELECT id FROM start_rules WHERE agent = ?1 AND source_kind = ?2 AND source = ?3
          AND kind = ?4 AND revoked_at_ms IS NULL
        """, key)
      if let row = live.first { return try Self.id(row[0]) }
      try store.database.execute(
        """
        INSERT INTO start_rules
          (agent, source_kind, source, kind, created_at_ms, after_seq)
        VALUES (?1, ?2, ?3, ?4, ?5, (SELECT coalesce(max(seq), 0) FROM messages))
        """, key + [.integer(created)])
      return try Self.id(try store.database.rows("SELECT last_insert_rowid()")[0][0])
    }
  }

  public func revoke(id: Int64, at instant: Date) throws {
    try store.database.execute(
      "UPDATE start_rules SET revoked_at_ms = ?2 WHERE id = ?1 AND revoked_at_ms IS NULL",
      [.integer(id), .integer(try StoreTime.milliseconds(of: instant))])
  }

  public func rules(agent: PrincipalID?) throws -> [StartRule] {
    try store.database.rows(
      """
      SELECT id, agent, source_kind, source, kind, created_at_ms, revoked_at_ms FROM start_rules
      WHERE ?1 IS NULL OR agent = ?1 ORDER BY id
      """, [agent.map { .text($0.rawValue) } ?? .null]
    ).map(Self.rule)
  }

  /// Walks the live rules and, for each, the pending deliveries of its agent after its boundary,
  /// by index: agents without a rule are never read. `CROSS JOIN` holds that order. A letter that
  /// two rules cover is counted once. `?4` is the greatest depth, `?5` the starts a root has.
  public static let waitingSQL = """
    WITH spent AS MATERIALIZED (
      SELECT root FROM start_roots WHERE charged = 1 GROUP BY root HAVING count(*) >= ?5),
    used_up AS MATERIALIZED (
      SELECT DISTINCT start_id FROM start_roots WHERE root IN (SELECT root FROM spent))
    SELECT r.agent, group_concat(DISTINCT r.kind), count(DISTINCT d.message_seq),
      min(m.created_at_ms) AS oldest
    FROM start_rules r
    CROSS JOIN principals a ON a.id = r.agent AND a.enabled = 1
    CROSS JOIN deliveries d
      ON d.recipient = r.agent AND d.state = 'pending' AND d.message_seq > r.after_seq
    CROSS JOIN messages m
      ON m.seq = d.message_seq AND m.sender <> r.agent AND m.depth IS NOT NULL AND m.depth <= ?4
    CROSS JOIN principals s ON s.id = m.sender AND s.enabled = 1
    WHERE r.revoked_at_ms IS NULL AND ?5 > 0
      AND CASE WHEN m.origin_start IS NULL THEN m.seq NOT IN (SELECT root FROM spent)
        ELSE m.origin_start NOT IN (SELECT start_id FROM used_up) END
      AND NOT EXISTS (
        SELECT 1 FROM start_letters n CROSS JOIN starts t ON t.id = n.start_id
        WHERE n.message_seq = d.message_seq AND n.role IN ('reason', 'shown')
          AND t.agent = r.agent)
      AND ((r.source_kind = 'principal' AND r.source = s.id)
        OR (r.source_kind = 'family' AND r.source = s.family))
    GROUP BY r.agent
    HAVING ?1 IS NULL OR oldest > ?1 OR (oldest = ?1 AND r.agent > ?2)
    ORDER BY oldest, r.agent
    LIMIT ?3
    """

  public func waiting(after cursor: StartCursor?, limit: Int, within reach: StartReach) throws
    -> [WaitingAgent]
  {
    try store.database.rows(
      Self.waitingSQL,
      [
        cursor.map { .integer($0.oldestAtMilliseconds) } ?? .null,
        cursor.map { .text($0.agent.rawValue) } ?? .null, .integer(Int64(limit)),
        .integer(Int64(reach.depth)), .integer(Int64(reach.root)),
      ]
    ).map { row in
      guard case .text(let agent) = row[0], case .text(let kinds) = row[1],
        case .integer(let count) = row[2], case .integer(let oldestAt) = row[3]
      else { throw StoreError.invalidStoredIdentity("waiting agent") }
      return WaitingAgent(
        principal: PrincipalID(agent),
        kinds: try kinds.split(separator: ",").map { name in
          guard let kind = StartKind(rawValue: String(name)) else {
            throw StoreError.invalidStoredIdentity("start rule")
          }
          return kind
        }, count: Int(count), oldestAt: Date(timeIntervalSince1970: Double(oldestAt) / 1000))
    }
  }

  public func hasPrincipals(inFamily family: String) throws -> Bool {
    try !store.database.rows(
      "SELECT 1 FROM principals WHERE family = ?1 LIMIT 1", [.text(family)]
    ).isEmpty
  }

  private static func columns(of source: StartSource) -> (kind: String, name: String) {
    switch source {
    case .principal(let id): return ("principal", id.rawValue)
    case .family(let family): return ("family", family)
    }
  }

  private static func id(_ value: SQLiteValue) throws -> Int64 {
    guard case .integer(let id) = value else {
      throw StoreError.invalidStoredIdentity("start rule")
    }
    return id
  }

  private static func rule(_ row: [SQLiteValue]) throws -> StartRule {
    guard case .text(let agent) = row[1], case .text(let sourceKind) = row[2],
      case .text(let name) = row[3], case .text(let kindName) = row[4],
      let kind = StartKind(rawValue: kindName), case .integer(let created) = row[5]
    else { throw StoreError.invalidStoredIdentity("start rule") }
    let source: StartSource
    switch sourceKind {
    case "principal": source = .principal(PrincipalID(name))
    case "family": source = .family(name)
    default: throw StoreError.invalidStoredIdentity("start rule")
    }
    var revoked: Date?
    if case .integer(let milliseconds) = row[6] {
      revoked = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }
    return StartRule(
      id: try id(row[0]), agent: PrincipalID(agent), source: source, kind: kind,
      createdAt: Date(timeIntervalSince1970: Double(created) / 1000), revokedAt: revoked)
  }
}
