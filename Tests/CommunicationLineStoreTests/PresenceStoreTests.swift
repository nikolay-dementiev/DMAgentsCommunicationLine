import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

@Suite struct PresenceStoreTests {
  private let scratch: TemporaryDirectory
  private let store: SQLiteStore
  private let raw: RawDatabase

  init() throws {
    scratch = try TemporaryDirectory()
    store = try SQLiteStore.open(
      at: scratch.storePath, busyTimeoutMilliseconds: 1000, migrations: SchemaMigrations.all)
    raw = try RawDatabase(path: scratch.storePath)
    try raw.execute("PRAGMA foreign_keys = ON")
    try raw.execute(
      """
      INSERT INTO principals (id, family, role, display_name, enabled, created_at_ms)
      VALUES ('a', 'alpha', NULL, 'a', 1, 1), ('b', 'alpha', NULL, 'b', 1, 2)
      """)
  }

  private func presence(
    session: String = "s1", state: SessionState = .open, process: ClientProcess? = .sample,
    coverage: ClientCoverage = .turnEnd, notify: Bool = false
  ) -> Presence {
    Presence(
      client: "some-client", coverage: coverage, notify: notify, sessionID: session, state: state,
      turn: .busy, process: process,
      reportedAt: Date(timeIntervalSince1970: 1_800_000_000.5))
  }

  @Test func test_save_readsBackEveryFieldOfThatPrincipalOnly() throws {
    let presences = SQLitePresenceStore(store: store)

    try presences.save(presence(notify: true), of: PrincipalID("a"))

    #expect(try presences.presence(of: PrincipalID("a")) == presence(notify: true), "every field")
    #expect(try presences.presence(of: PrincipalID("b")) == nil, "nobody else")
  }

  @Test func test_save_replacesTheRowOfThePrincipal() throws {
    let presences = SQLitePresenceStore(store: store)
    try presences.save(presence(notify: true), of: PrincipalID("a"))
    // Every column differs, so a column the replacement forgets is seen.
    let next = Presence(
      client: "other-client", coverage: .nothing, notify: false, sessionID: "s2", state: .ended,
      turn: .idle, process: nil, reportedAt: Date(timeIntervalSince1970: 1_800_000_100))

    try presences.save(next, of: PrincipalID("a"))

    #expect(try presences.presences() == [PrincipalID("a"): next], "one row, the last report")
  }

  @Test func test_save_ofNoSuchPrincipal_isRefused() throws {
    #expect(throws: (any Error).self) {
      try SQLitePresenceStore(store: store).save(presence(), of: PrincipalID("nobody"))
    }
  }

  /// The column values of a row the checks accept.
  private static let accepted = [
    "principal": "'a'", "client": "'c'", "coverage": "'wakes'", "notify": "0",
    "session_id": "'s'", "state": "'open'", "turn": "'idle'", "client_pid": "5",
    "client_pid_start_ms": "1", "reported_at_ms": "1",
  ]

  private func insert(changing changes: [String: String]) throws {
    let row = Self.accepted.merging(changes) { $1 }
    let columns = row.keys.sorted()
    try raw.execute(
      """
      INSERT INTO presence (\(columns.joined(separator: ", ")))
      VALUES (\(columns.compactMap { row[$0] }.joined(separator: ", ")))
      """)
  }

  @Test(arguments: [
    ["coverage": "'resume'"], ["notify": "2"], ["state": "'gone'"], ["turn": "'waiting'"],
    ["client": "''"], ["client": "'\(String(repeating: "x", count: 41))'"],
    ["session_id": "''"], ["session_id": "'\(String(repeating: "é", count: 101))'"],
    ["client_pid": "0"], ["client_pid": "100000"], ["client_pid_start_ms": "NULL"],
    ["client_pid": "NULL", "client_pid_start_ms": "NULL"],
  ])
  func test_theTable_refusesAValueOutsideItsSet(_ changes: [String: String]) throws {
    #expect(throws: RawDatabaseError.self, "\(changes)") { try insert(changing: changes) }
  }

  @Test(arguments: [
    ["reported_at_ms": "'soon'"], ["client_pid": "'abc'"], ["client_pid": "5.5"],
    ["client_pid_start_ms": "'abc'"], ["client_pid_start_ms": "1.5"], ["notify": "x'00'"],
    ["client": "x'61'"], ["session_id": "x'61'"], ["coverage": "x'77616b6573'"],
    ["state": "x'6f70656e'"], ["turn": "x'69646c65'"],
  ])
  func test_theTable_refusesAValueOfAnotherType(_ changes: [String: String]) throws {
    #expect(throws: RawDatabaseError.self, "\(changes)") { try insert(changing: changes) }
  }

  @Test(arguments: [
    [:], ["state": "'ended'", "client_pid": "NULL", "client_pid_start_ms": "NULL"],
    ["session_id": "'\(String(repeating: "é", count: 100))'"],
  ])
  func test_theTable_acceptsTheEdgesOfItsSets(_ changes: [String: String]) throws {
    try insert(changing: changes)

    #expect(try raw.integer("SELECT count(*) FROM presence") == 1, "\(changes)")
  }
}

extension ClientProcess {
  fileprivate static let sample = ClientProcess(id: 4321, startMilliseconds: 1_799_999_000_000)
}
