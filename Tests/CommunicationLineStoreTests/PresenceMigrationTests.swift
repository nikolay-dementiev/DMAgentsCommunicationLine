import CommunicationLineStore
import Foundation
import Testing

/// Schema version 11 adds the presence of client sessions and changes nothing that was there.
@Suite struct PresenceMigrationTests {
  private func open(_ scratch: TemporaryDirectory, _ migrations: [Migration]) throws -> SQLiteStore
  {
    try SQLiteStore.open(
      at: scratch.storePath, busyTimeoutMilliseconds: 1000, migrations: migrations)
  }

  private func seed(_ scratch: TemporaryDirectory, version: Int) throws -> RawDatabase {
    _ = try open(scratch, Array(SchemaMigrations.all.prefix(version)))
    let raw = try RawDatabase(path: scratch.storePath)
    try raw.execute(
      """
      INSERT INTO principals (id, family, role, display_name, enabled, created_at_ms)
      VALUES ('a', 'alpha', 'head', 'a', 1, 1), ('b', 'alpha', 'agent', 'b', 0, 2)
      """)
    return raw
  }

  @Test(arguments: 2...10)
  func test_migrating_addsAnEmptyPresenceTableAndKeepsThePrincipals(from version: Int) throws {
    let scratch = try TemporaryDirectory()
    let raw = try seed(scratch, version: version)

    let store = try open(scratch, SchemaMigrations.all)

    #expect(try store.schemaVersion() == 14, "from \(version): the latest version")
    #expect(try raw.integer("SELECT count(*) FROM presence") == 0, "from \(version): empty")
    #expect(try raw.integer("SELECT count(*) FROM principals") == 2, "from \(version): kept")
    #expect(
      try raw.integer("SELECT count(*) FROM pragma_foreign_key_check") == 0,
      "from \(version): foreign keys")
    #expect(try raw.text("PRAGMA integrity_check") == "ok", "from \(version): integrity")
  }

  @Test func test_aMigrationThatFails_leavesVersionTenWithoutTheTable() throws {
    let scratch = try TemporaryDirectory()
    let raw = try seed(scratch, version: 10)
    let eleven = try #require(SchemaMigrations.all.first { $0.version == 11 })
    let broken = Migration(
      version: 11, statements: eleven.statements + ["INSERT INTO no_such_table VALUES (1)"])

    #expect(throws: (any Error).self) {
      try open(scratch, Array(SchemaMigrations.all.prefix(10)) + [broken])
    }

    #expect(try raw.integer("PRAGMA user_version") == 10, "still version 10")
    #expect(try raw.tableExists("presence") == false, "no table left behind")
    #expect(try raw.integer("SELECT count(*) FROM principals") == 2, "nothing lost")
  }
}
