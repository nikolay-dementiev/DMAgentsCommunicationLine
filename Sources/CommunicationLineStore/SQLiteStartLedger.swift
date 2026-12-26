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
      SELECT id, session_id, client_pid, client_pid_start_ms, activity_at_ms IS NOT NULL,
        posted_at_ms IS NOT NULL
      FROM starts WHERE agent = ?1 AND ended_at_ms IS NULL
      """, [.text(agent.rawValue)])
    guard let row = rows.first else { return nil }
    guard case .integer(let id) = row[0], case .text(let session) = row[1],
      case .integer(let number) = row[2], let pid = Int32(exactly: number),
      case .integer(let started) = row[3], case .integer(let active) = row[4],
      case .integer(let posted) = row[5]
    else { throw StoreError.invalidStoredIdentity("open start") }
    return OpenStartRecord(
      id: id, sessionID: session,
      process: ClientProcess(id: pid, startMilliseconds: started), hasActivity: active != 0,
      isPosted: posted != 0)
  }

  public func end(start id: Int64, as outcome: StartOutcome, at instant: Date) throws {
    try store.database.execute(
      """
      UPDATE starts SET ended_at_ms = ?1, outcome = ?2 WHERE id = ?3 AND ended_at_ms IS NULL
      """,
      [
        .integer(try StoreTime.milliseconds(of: instant)), .text(outcome.rawValue), .integer(id),
      ])
  }

  public func markNotPosted(start id: Int64, at instant: Date) throws {
    try store.database.execute(
      """
      UPDATE starts SET outcome = 'not_posted', ended_at_ms = coalesce(ended_at_ms, ?1),
        used_cents = 0, shown_through = NULL
      WHERE id = ?2
      """, [.integer(try StoreTime.milliseconds(of: instant)), .integer(id)])
    // The roots stay, for a letter may have been written in this start.
    try store.database.execute(
      "UPDATE start_roots SET charged = 0 WHERE start_id = ?1", [.integer(id)])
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
  /// a root has. Mail at or under the greatest mark of the agent was seen by an earlier start. A
  /// root is used up when `?3` starts are charged to it; a letter written in a start has the roots
  /// that start had then, the ones brought by a letter before it.
  static let candidatesSQL = """
    WITH spent AS MATERIALIZED (
      SELECT root FROM start_roots WHERE charged = 1 GROUP BY root HAVING count(*) >= ?3),
    used_up AS MATERIALIZED (
      SELECT start_id, min(brought_by) AS since FROM start_roots
      WHERE root IN (SELECT root FROM spent) GROUP BY start_id)
    SELECT d.message_seq AS seq, m.sender AS sender
    FROM deliveries d
    CROSS JOIN messages m ON m.seq = d.message_seq
    CROSS JOIN principals s ON s.id = m.sender AND s.enabled = 1
    CROSS JOIN principals a ON a.id = d.recipient AND a.enabled = 1
    LEFT JOIN used_up u ON u.start_id = m.origin_start
    WHERE d.recipient = ?1 AND d.state = 'pending' AND m.sender <> ?1
      AND d.message_seq > coalesce((SELECT max(shown_through) FROM starts WHERE agent = ?1), 0)
      AND m.depth IS NOT NULL AND m.depth <= ?2 AND ?3 > 0
      AND CASE WHEN m.origin_start IS NULL THEN m.seq NOT IN (SELECT root FROM spent)
        ELSE u.since IS NULL OR u.since >= m.seq END
      AND EXISTS (
        SELECT 1 FROM start_rules r
        WHERE r.agent = ?1 AND r.revoked_at_ms IS NULL AND d.message_seq > r.after_seq
          AND ((r.source_kind = 'principal' AND r.source = s.id)
            OR (r.source_kind = 'family' AND r.source = s.family)))
    """

  public func candidateSenders(of agent: PrincipalID, within reach: StartReach) throws
    -> Set<PrincipalID>
  {
    let rows = try store.database.rows(
      "SELECT DISTINCT sender FROM (\(Self.candidatesSQL))",
      Self.bindings(agent, reach))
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
    let letters = try noteReasons(of: start.agent, in: id, within: reach, blocked: blocked)
    // Written last: what counts is read against the marks of the earlier starts.
    try store.database.execute(
      """
      UPDATE starts SET letters = ?3, shown_through = (
        SELECT max(message_seq) FROM deliveries WHERE recipient = ?1 AND state = 'pending')
      WHERE id = ?2
      """, [.text(start.agent.rawValue), .integer(id), .integer(Int64(letters))])
    return (id, letters)
  }

  /// Writes what the reasons bring into the start: their senders, their greatest depth and their
  /// roots, which the start is charged for. Returns how many reasons there are. Mail that only
  /// waited brings nothing.
  private func noteReasons(
    of agent: PrincipalID, in start: Int64, within reach: StartReach, blocked: Set<PrincipalID>
  ) throws -> Int {
    let names = blocked.map(\.rawValue).sorted()
    let places = names.indices.map { "?\($0 + 4)" }.joined(separator: ", ")
    let reasons = """
      SELECT c.seq, c.sender, m.depth, m.origin_start FROM (\(Self.candidatesSQL)) c
      CROSS JOIN messages m ON m.seq = c.seq WHERE c.sender NOT IN (\(places))
      """
    let bindings = Self.bindings(agent, reach) + names.map { SQLiteValue.text($0) }
    // The statements that write name the start after the parameters of the reasons.
    let id = "?\(bindings.count + 1)"
    let writing = bindings + [.integer(start)]
    try store.database.execute(
      "INSERT INTO start_senders (start_id, sender) SELECT DISTINCT \(id), sender FROM (\(reasons))",
      writing)
    let rows = try store.database.rows(
      "SELECT count(*), coalesce(max(depth), 0) FROM (\(reasons))", bindings)
    guard case .integer(let letters)? = rows.first?.first,
      case .integer(let depth)? = rows.first?.last
    else { throw StoreError.invalidStoredIdentity("start") }
    try store.database.execute(
      "UPDATE starts SET depth = ?1 WHERE id = ?2", [.integer(depth), .integer(start)])
    // Last: a root charged here changes which letters count.
    try store.database.execute(
      """
      INSERT INTO start_roots (start_id, root, charged, brought_by)
      SELECT \(id), root, 1, 0 FROM (
        SELECT seq AS root FROM (\(reasons)) WHERE origin_start IS NULL
        UNION
        SELECT r.root FROM (
          SELECT origin_start, max(seq) AS latest FROM (\(reasons))
          WHERE origin_start IS NOT NULL GROUP BY origin_start) o
        CROSS JOIN start_roots r ON r.start_id = o.origin_start AND r.brought_by < o.latest)
      """, writing)
    return Int(letters)
  }

  private func integer(_ sql: String, _ bindings: [SQLiteValue]) throws -> Int64 {
    guard case .integer(let value)? = try store.database.rows(sql, bindings).first?.first else {
      throw StoreError.invalidStoredIdentity("start")
    }
    return value
  }

  private static func bindings(_ agent: PrincipalID, _ reach: StartReach) -> [SQLiteValue] {
    [.text(agent.rawValue), .integer(Int64(reach.depth)), .integer(Int64(reach.root))]
  }

  private static func instant(_ milliseconds: Int64) -> Date {
    Date(timeIntervalSince1970: Double(milliseconds) / 1000)
  }
}
