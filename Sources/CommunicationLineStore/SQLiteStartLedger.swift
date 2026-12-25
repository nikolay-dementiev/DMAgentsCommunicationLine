import CommunicationLineApplication
import CommunicationLineDomain
import Foundation

/// Admits and writes starts in the SQLite database. Every statement about letters works on the
/// whole set at once: an agent may have as many pending letters as its quota allows.
public final class SQLiteStartLedger: StartLedger {
  private let store: SQLiteStore

  public init(store: SQLiteStore) {
    self.store = store
  }

  public func atomically<Result>(_ body: () throws -> Result) throws -> Result {
    try store.database.transaction(body)
  }

  public func openStart(of agent: PrincipalID) throws -> OpenStartRecord? {
    let rows = try store.database.rows(
      """
      SELECT id, session_id, client_pid, client_pid_start_ms, activity_at_ms IS NOT NULL
      FROM starts WHERE agent = ?1 AND ended_at_ms IS NULL
      """, [.text(agent.rawValue)])
    guard let row = rows.first else { return nil }
    guard case .integer(let id) = row[0], case .text(let session) = row[1],
      case .integer(let number) = row[2], let pid = Int32(exactly: number),
      case .integer(let started) = row[3], case .integer(let active) = row[4]
    else { throw StoreError.invalidStoredIdentity("open start") }
    return OpenStartRecord(
      id: id, sessionID: session,
      process: ClientProcess(id: pid, startMilliseconds: started), hasActivity: active != 0)
  }

  public func end(start id: Int64, as outcome: StartOutcome, at instant: Date) throws {
    try store.database.execute(
      """
      UPDATE starts SET ended_at_ms = ?1, outcome = ?2,
        used_cents = CASE WHEN ?2 = 'not_posted' THEN 0 ELSE used_cents END
      WHERE id = ?3 AND ended_at_ms IS NULL
      """,
      [
        .integer(try StoreTime.milliseconds(of: instant)), .text(outcome.rawValue), .integer(id),
      ])
  }

  public func markActivity(start id: Int64, at instant: Date) throws {
    try store.database.execute(
      "UPDATE starts SET activity_at_ms = ?1 WHERE id = ?2 AND activity_at_ms IS NULL",
      [.integer(try StoreTime.milliseconds(of: instant)), .integer(id)])
  }

  public func markPosted(start id: Int64, at instant: Date) throws {
    try store.database.execute(
      "UPDATE starts SET posted_at_ms = ?1 WHERE id = ?2 AND posted_at_ms IS NULL",
      [.integer(try StoreTime.milliseconds(of: instant)), .integer(id)])
  }

  public func progress(ofStart id: Int64) throws -> StartProgress? {
    let rows = try store.database.rows(
      "SELECT posted_at_ms IS NOT NULL, outcome FROM starts WHERE id = ?1", [.integer(id)])
    guard let row = rows.first else { return nil }
    guard case .integer(let posted) = row[0] else {
      throw StoreError.invalidStoredIdentity("start")
    }
    var outcome: StartOutcome?
    if case .text(let name) = row[1] {
      guard let known = StartOutcome(rawValue: name) else {
        throw StoreError.invalidStoredIdentity("start")
      }
      outcome = known
    }
    return StartProgress(isPosted: posted != 0, outcome: outcome)
  }

  /// The pending letters of `?1` that may be a reason: `?2` is the greatest depth, `?3` the starts
  /// a root has, `?4` a start whose own notes do not count as earlier ones. A root is used up
  /// when `?3` starts are charged to it; a letter written in a start has the roots of that start.
  static let candidatesSQL = """
    WITH spent AS MATERIALIZED (
      SELECT root FROM start_roots WHERE charged = 1 GROUP BY root HAVING count(*) >= ?3),
    used_up AS MATERIALIZED (
      SELECT DISTINCT start_id FROM start_roots WHERE root IN (SELECT root FROM spent))
    SELECT d.message_seq AS seq, m.sender AS sender
    FROM deliveries d
    CROSS JOIN messages m ON m.seq = d.message_seq
    CROSS JOIN principals s ON s.id = m.sender AND s.enabled = 1
    CROSS JOIN principals a ON a.id = d.recipient AND a.enabled = 1
    WHERE d.recipient = ?1 AND d.state = 'pending' AND m.sender <> ?1
      AND m.depth IS NOT NULL AND m.depth <= ?2 AND ?3 > 0
      AND CASE WHEN m.origin_start IS NULL THEN m.seq NOT IN (SELECT root FROM spent)
        ELSE m.origin_start NOT IN (SELECT start_id FROM used_up) END
      AND EXISTS (
        SELECT 1 FROM start_rules r
        WHERE r.agent = ?1 AND r.revoked_at_ms IS NULL AND d.message_seq > r.after_seq
          AND ((r.source_kind = 'principal' AND r.source = s.id)
            OR (r.source_kind = 'family' AND r.source = s.family)))
      AND NOT EXISTS (
        SELECT 1 FROM start_letters n CROSS JOIN starts t ON t.id = n.start_id
        WHERE n.message_seq = d.message_seq AND n.role IN ('reason', 'shown')
          AND t.agent = ?1 AND t.id <> ?4)
    """

  public func candidateSenders(of agent: PrincipalID, within reach: StartReach) throws
    -> Set<PrincipalID>
  {
    let rows = try store.database.rows(
      "SELECT DISTINCT sender FROM (\(Self.candidatesSQL))",
      Self.bindings(agent, reach, start: 0))
    return Set(
      try rows.map { row in
        guard case .text(let sender) = row[0] else {
          throw StoreError.invalidStoredIdentity("candidate letter")
        }
        return PrincipalID(sender)
      })
  }

  public func pairStarts(of agent: PrincipalID, after instant: Date) throws -> [PrincipalID: [Date]]
  {
    let rows = try store.database.rows(
      """
      SELECT n.sender, t.reserved_at_ms FROM starts t
      CROSS JOIN start_senders n ON n.start_id = t.id
      WHERE t.reserved_at_ms > ?2 AND t.agent = ?1
      """, [.text(agent.rawValue), .integer(try StoreTime.milliseconds(of: instant))])
    var found: [PrincipalID: [Date]] = [:]
    for row in rows {
      guard case .text(let sender) = row[0], case .integer(let reserved) = row[1] else {
        throw StoreError.invalidStoredIdentity("start sender")
      }
      found[PrincipalID(sender), default: []].append(Self.instant(reserved))
    }
    return found
  }

  public func starts(after instant: Date) throws -> [PastStart] {
    try store.database.rows(
      """
      SELECT agent, warmth, coalesce(used_cents, reserved_cents), reserved_at_ms FROM starts
      WHERE reserved_at_ms > ?1
      """, [.integer(try StoreTime.milliseconds(of: instant))]
    ).map { row in
      guard case .text(let agent) = row[0], case .text(let name) = row[1],
        let warmth = StartWarmth(rawValue: name), case .integer(let cents) = row[2],
        case .integer(let reserved) = row[3]
      else { throw StoreError.invalidStoredIdentity("start") }
      return PastStart(
        agent: PrincipalID(agent), warmth: warmth, cents: Int(cents),
        reservedAt: Self.instant(reserved))
    }
  }

  public func reserve(_ start: NewStart, within reach: StartReach, blocked: Set<PrincipalID>)
    throws -> (id: Int64, letters: Int)
  {
    try store.database.execute(
      """
      INSERT INTO starts (agent, kind, session_id, client_pid, client_pid_start_ms,
        reserved_at_ms, warmth, reserved_cents, depth)
      VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, 0)
      """,
      [
        .text(start.agent.rawValue), .text(start.kind.rawValue), .text(start.sessionID),
        .integer(Int64(start.process.id)), .integer(start.process.startMilliseconds),
        .integer(try StoreTime.milliseconds(of: start.reservedAt)),
        .text(start.warmth.rawValue), .integer(Int64(start.cents)),
      ])
    let id = try integer("SELECT last_insert_rowid()", [])
    try noteLetters(of: start.agent, in: id, within: reach, blocked: blocked)
    try noteSenders(of: id)
    try noteRoots(of: id)
    try store.database.execute(
      """
      UPDATE starts SET depth = (
        SELECT coalesce(max(m.depth), 0) FROM start_letters n
        CROSS JOIN messages m ON m.seq = n.message_seq WHERE n.start_id = ?1)
      WHERE id = ?1
      """, [.integer(id)])
    let letters = try integer(
      "SELECT count(*) FROM start_letters WHERE start_id = ?1 AND role = 'reason'", [.integer(id)])
    return (id, Int(letters))
  }

  private func noteLetters(
    of agent: PrincipalID, in start: Int64, within reach: StartReach, blocked: Set<PrincipalID>
  ) throws {
    let names = blocked.map(\.rawValue).sorted()
    let places = names.indices.map { "?\($0 + 5)" }.joined(separator: ", ")
    try store.database.execute(
      """
      INSERT INTO start_letters (start_id, message_seq, role)
      SELECT ?4, seq, 'reason' FROM (\(Self.candidatesSQL)) WHERE sender NOT IN (\(places))
      """, Self.bindings(agent, reach, start: start) + names.map { .text($0) })
    try store.database.execute(
      """
      INSERT OR IGNORE INTO start_letters (start_id, message_seq, role)
      SELECT ?2, message_seq, 'shown' FROM deliveries WHERE recipient = ?1 AND state = 'pending'
      """, [.text(agent.rawValue), .integer(start)])
  }

  private func noteSenders(of start: Int64) throws {
    try store.database.execute(
      """
      INSERT INTO start_senders (start_id, sender)
      SELECT DISTINCT ?1, m.sender FROM start_letters n
      CROSS JOIN messages m ON m.seq = n.message_seq
      WHERE n.start_id = ?1 AND n.role = 'reason'
      """, [.integer(start)])
  }

  /// The roots of every noted letter; a start is charged for the roots of its reasons only.
  private func noteRoots(of start: Int64) throws {
    try store.database.execute(
      """
      INSERT INTO start_roots (start_id, root, charged)
      SELECT ?1, root, max(charged) FROM (
        SELECT n.message_seq AS root, n.role = 'reason' AS charged FROM start_letters n
        CROSS JOIN messages m ON m.seq = n.message_seq
        WHERE n.start_id = ?1 AND m.origin_start IS NULL
        UNION ALL
        SELECT r.root, o.charged FROM (
          SELECT m.origin_start AS origin, max(n.role = 'reason') AS charged FROM start_letters n
          CROSS JOIN messages m ON m.seq = n.message_seq
          WHERE n.start_id = ?1 AND m.origin_start IS NOT NULL
          GROUP BY m.origin_start) o
        CROSS JOIN start_roots r ON r.start_id = o.origin)
      GROUP BY root
      """, [.integer(start)])
  }

  private func integer(_ sql: String, _ bindings: [SQLiteValue]) throws -> Int64 {
    guard case .integer(let value)? = try store.database.rows(sql, bindings).first?.first else {
      throw StoreError.invalidStoredIdentity("start")
    }
    return value
  }

  private static func bindings(_ agent: PrincipalID, _ reach: StartReach, start: Int64)
    -> [SQLiteValue]
  {
    [
      .text(agent.rawValue), .integer(Int64(reach.depth)), .integer(Int64(reach.root)),
      .integer(start),
    ]
  }

  private static func instant(_ milliseconds: Int64) -> Date {
    Date(timeIntervalSince1970: Double(milliseconds) / 1000)
  }
}
