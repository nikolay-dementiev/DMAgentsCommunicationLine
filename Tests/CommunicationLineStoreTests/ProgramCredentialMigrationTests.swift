import CommunicationLineStore
import Foundation
import Testing

/// Schema version 13 keeps the credentials of programs in one table: the observer's rows move
/// there, live and revoked, and their table goes.
struct ProgramCredentialMigrationTests {
  private let live = String(repeating: "a", count: 64)
  private let revoked = String(repeating: "b", count: 64)
  private let other = String(repeating: "c", count: 64)

  private func open(_ scratch: TemporaryDirectory, _ migrations: [Migration]) throws -> SQLiteStore
  {
    try SQLiteStore.open(
      at: scratch.storePath, busyTimeoutMilliseconds: 1000, migrations: migrations)
  }

  @Test func test_migrating_movesEveryObserverRow_andDropsTheOldTable() throws {
    let scratch = try TemporaryDirectory()
    _ = try open(scratch, Array(SchemaMigrations.all.prefix(12)))
    let raw = try RawDatabase(path: scratch.storePath)
    try raw.execute(
      """
      INSERT INTO observer_credential (digest, issued_at_ms, revoked_at_ms)
      VALUES ('\(revoked)', 1, 2), ('\(live)', 3, NULL);
      """)

    _ = try open(scratch, SchemaMigrations.all)

    #expect(
      try raw.text(
        """
        SELECT group_concat(kind || ':' || digest || ':' || issued_at_ms || ':'
          || ifnull(revoked_at_ms, '-'), ' ') FROM (SELECT * FROM program_credentials ORDER BY id)
        """) == "observer:\(revoked):1:2 observer:\(live):3:-",
      "both rows are there, as they were")
    #expect(
      try raw.integer("SELECT count(*) FROM sqlite_master WHERE name LIKE 'observer_%'") == 0,
      "the old table and its index are gone")
  }

  @Test func test_theDatabase_allowsOneLiveRowOfEachKind_andNoOtherKind() throws {
    let scratch = try TemporaryDirectory()
    _ = try open(scratch, SchemaMigrations.all)
    let raw = try RawDatabase(path: scratch.storePath)
    func insert(_ kind: String, _ digest: String) throws {
      try raw.execute(
        """
        INSERT INTO program_credentials (kind, digest, issued_at_ms)
        VALUES ('\(kind)', '\(digest)', 0)
        """)
    }

    try insert("observer", live)
    try insert("starter", revoked)

    #expect(throws: RawDatabaseError.self, "a second live observer") {
      try insert("observer", other)
    }
    #expect(throws: RawDatabaseError.self, "a second live starter") { try insert("starter", other) }
    #expect(throws: RawDatabaseError.self, "a kind that does not exist") {
      try insert("owner", other)
    }
    try raw.execute("UPDATE program_credentials SET revoked_at_ms = 1 WHERE kind = 'starter'")
    try insert("starter", other)
  }
}
