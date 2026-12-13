import CommunicationLineApplication
import CommunicationLineDomain
import Foundation

/// Stores the presence of client sessions in the SQLite database.
public final class SQLitePresenceStore: PresenceStore {
  private let store: SQLiteStore

  public init(store: SQLiteStore) {
    self.store = store
  }

  public func save(_ presence: Presence, of principal: PrincipalID) throws {
    try store.database.execute(
      """
      INSERT INTO presence
        (principal, client, coverage, notify, session_id, state, turn, client_pid,
         client_pid_start_ms, reported_at_ms)
      VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
      ON CONFLICT (principal) DO UPDATE SET
        client = excluded.client, coverage = excluded.coverage, notify = excluded.notify,
        session_id = excluded.session_id, state = excluded.state, turn = excluded.turn,
        client_pid = excluded.client_pid, client_pid_start_ms = excluded.client_pid_start_ms,
        reported_at_ms = excluded.reported_at_ms
      """,
      [
        .text(principal.rawValue), .text(presence.client), .text(presence.coverage.rawValue),
        .integer(presence.notify ? 1 : 0), .text(presence.sessionID),
        .text(presence.state.rawValue), .text(presence.turn.rawValue),
        presence.process.map { .integer(Int64($0.id)) } ?? .null,
        presence.process.map { .integer($0.startMilliseconds) } ?? .null,
        .integer(try StoreTime.milliseconds(of: presence.reportedAt)),
      ])
  }

  public func presence(of principal: PrincipalID) throws -> Presence? {
    try read(where: "principal = ?1", [.text(principal.rawValue)])[principal]
  }

  public func presences() throws -> [PrincipalID: Presence] {
    try read(where: "1", [])
  }

  private func read(where condition: String, _ values: [SQLiteValue]) throws
    -> [PrincipalID: Presence]
  {
    let rows = try store.database.rows(
      """
      SELECT principal, client, coverage, notify, session_id, state, turn, client_pid,
             client_pid_start_ms, reported_at_ms
      FROM presence WHERE \(condition)
      """,
      values)
    return try Dictionary(uniqueKeysWithValues: rows.map(Self.entry))
  }

  private static func entry(_ row: [SQLiteValue]) throws -> (PrincipalID, Presence) {
    guard case .text(let principal) = row[0] else {
      throw StoreError.invalidStoredIdentity("presence")
    }
    guard case .text(let client) = row[1],
      case .text(let coverageName) = row[2], let coverage = ClientCoverage(rawValue: coverageName),
      case .integer(let notify) = row[3], case .text(let session) = row[4],
      case .text(let stateName) = row[5], let state = SessionState(rawValue: stateName),
      case .text(let turnName) = row[6], let turn = TurnState(rawValue: turnName),
      case .integer(let reported) = row[9]
    else { throw StoreError.invalidStoredIdentity("presence of \(principal)") }
    return (
      PrincipalID(principal),
      Presence(
        client: client, coverage: coverage, notify: notify == 1, sessionID: session, state: state,
        turn: turn, process: try process(id: row[7], start: row[8]),
        reportedAt: Date(timeIntervalSince1970: Double(reported) / 1000))
    )
  }

  private static func process(id: SQLiteValue, start: SQLiteValue) throws -> ClientProcess? {
    if id == .null, start == .null { return nil }
    guard case .integer(let number) = id, let pid = Int32(exactly: number),
      case .integer(let startMilliseconds) = start
    else { throw StoreError.invalidStoredIdentity("presence process") }
    return ClientProcess(id: pid, startMilliseconds: startMilliseconds)
  }
}
