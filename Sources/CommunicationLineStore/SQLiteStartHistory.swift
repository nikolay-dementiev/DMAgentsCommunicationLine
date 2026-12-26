import CommunicationLineApplication
import CommunicationLineDomain
import Foundation

public struct SQLiteStartHistory: StartHistory {
  private let store: SQLiteStore

  public init(store: SQLiteStore) {
    self.store = store
  }

  /// `?1` is the agent or NULL, `?2` the id to stay under or NULL, `?3` the most rows. What waits
  /// is counted only for the rows that show it.
  public static func listSQL(_ selection: StartSelection) -> String {
    // Of the pending letters only those a live start rule covers: no start is made for another.
    let waiting = """
      d.recipient = s.agent AND d.state = 'pending' AND d.message_seq <= s.shown_through
      AND EXISTS (SELECT 1 FROM messages x
        CROSS JOIN principals p ON p.id = x.sender
        CROSS JOIN start_rules r ON r.agent = s.agent AND r.revoked_at_ms IS NULL
          AND x.seq > r.after_seq
          AND ((r.source_kind = 'principal' AND r.source = p.id)
            OR (r.source_kind = 'family' AND r.source = p.family))
        WHERE x.seq = d.message_seq AND x.sender <> s.agent AND x.depth IS NOT NULL)
      """
    let narrowed: String
    switch selection {
    case .all: narrowed = ""
    case .open: narrowed = "AND s.ended_at_ms IS NULL"
    case .latest:
      narrowed = """
        AND s.id IN (
          SELECT max(id) FROM starts GROUP BY agent
          UNION
          SELECT (SELECT m.id FROM starts m WHERE m.agent = a.agent AND m.shown_through IS NOT NULL
            ORDER BY m.shown_through DESC LIMIT 1)
          FROM (SELECT DISTINCT agent FROM starts) a)
        """
    }
    return """
      SELECT s.id, s.agent, s.kind, s.warmth, s.reserved_cents, s.used_cents, s.letters,
        s.reserved_at_ms, s.posted_at_ms, s.activity_at_ms, s.ended_at_ms, s.outcome,
        CASE WHEN s.shown_through = (SELECT max(shown_through) FROM starts WHERE agent = s.agent)
          THEN (SELECT count(*) FROM deliveries d WHERE \(waiting))
        END,
        CASE WHEN s.shown_through = (SELECT max(shown_through) FROM starts WHERE agent = s.agent)
          THEN (SELECT min(m.created_at_ms) FROM deliveries d
            CROSS JOIN messages m ON m.seq = d.message_seq WHERE \(waiting))
        END
      FROM starts s
      WHERE (?1 IS NULL OR s.agent = ?1) AND (?2 IS NULL OR s.id < ?2) \(narrowed)
      ORDER BY s.id DESC LIMIT ?3
      """
  }

  public func records(matching query: StartQuery, limit: Int) throws -> [StartRecord] {
    try store.database.rows(
      Self.listSQL(query.selection),
      [
        query.agent.map { .text($0.rawValue) } ?? .null,
        query.before.map { .integer($0) } ?? .null, .integer(Int64(limit)),
      ]
    ).map(Self.record)
  }

  private static func record(_ row: [SQLiteValue]) throws -> StartRecord {
    guard case .integer(let id) = row[0], case .text(let agent) = row[1],
      case .text(let kindName) = row[2], let kind = StartKind(rawValue: kindName),
      case .text(let warmthName) = row[3], let warmth = StartWarmth(rawValue: warmthName),
      case .integer(let reserved) = row[4], case .integer(let letters) = row[6],
      case .integer(let reservedAt) = row[7]
    else { throw StoreError.invalidStoredIdentity("start") }
    func number(_ column: Int) -> Int64? {
      guard case .integer(let value) = row[column] else { return nil }
      return value
    }
    func instant(_ column: Int) -> Date? {
      number(column).map { Date(timeIntervalSince1970: Double($0) / 1000) }
    }
    var outcome: StartOutcome?
    if case .text(let name) = row[11] {
      guard let known = StartOutcome(rawValue: name) else {
        throw StoreError.invalidStoredIdentity("start")
      }
      outcome = known
    }
    return StartRecord(
      id: id, agent: PrincipalID(agent), kind: kind, warmth: warmth, reservedCents: Int(reserved),
      usedCents: number(5).map { Int($0) }, letters: Int(letters),
      reservedAt: Date(timeIntervalSince1970: Double(reservedAt) / 1000), postedAt: instant(8),
      activityAt: instant(9), endedAt: instant(10), outcome: outcome,
      left: number(12).map { Int($0) }, leftOldestAt: instant(13))
  }
}
