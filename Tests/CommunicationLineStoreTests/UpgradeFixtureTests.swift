import CommunicationLineApplication
import CommunicationLineStore
import Foundation
import SQLite3
import Testing

/// Whole stores of released versions, opened by the current migrations. `Fixtures/upgrade/schema-6`
/// is the store of 0.1.0, `schema-10` the store of 0.2.0 and `schema-11` the store of 0.3.0, `schema-12` the store of 0.4.0, `schema-13` one with a right to start; each was written by the programs of
/// that release (see the note beside it), not by the migrations of today.
@Suite struct UpgradeFixtureTests {
  private static let released = [
    "schema-6", "schema-9", "schema-10", "schema-11", "schema-12", "schema-13",
  ]

  /// A copy of the fixture's database inside a scratch folder, so that the fixture stays as it is.
  private func copy(of name: String) throws -> TemporaryDirectory {
    let scratch = try TemporaryDirectory()
    let source = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/upgrade/\(name)/store/commline.sqlite")
    let folder = scratch.storePath.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try FileManager.default.copyItem(at: source, to: scratch.storePath)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: scratch.storePath.path)
    return scratch
  }

  private func open(_ scratch: TemporaryDirectory, _ migrations: [Migration] = SchemaMigrations.all)
    throws -> SQLiteStore
  {
    try SQLiteStore.open(
      at: scratch.storePath, busyTimeoutMilliseconds: 1000, migrations: migrations)
  }

  /// Every row of every table, as sorted text, by table name; the tables that exist in `names`
  /// only, or all tables when `names` is nil.
  /// Read from a private copy, so that reading leaves no write-ahead log next to the store.
  private func rows(
    of path: URL, tables names: Set<String>? = nil, columns: [String: [String]]? = nil
  )
    throws -> [String: [String]]
  {
    let scratch = try TemporaryDirectory()
    let snapshot = scratch.url.appendingPathComponent("copy.sqlite")
    try FileManager.default.copyItem(at: path, to: snapshot)
    for suffix in ["-wal"] where FileManager.default.fileExists(atPath: path.path + suffix) {
      try FileManager.default.copyItem(
        at: URL(fileURLWithPath: path.path + suffix),
        to: URL(fileURLWithPath: snapshot.path + suffix))
    }
    var handle: OpaquePointer?
    guard sqlite3_open_v2(snapshot.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
      throw RawDatabaseError.open("open")
    }
    defer { sqlite3_close(handle) }
    func lines(_ sql: String) throws -> [String] {
      var statement: OpaquePointer?
      guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
        throw RawDatabaseError.statement(String(cString: sqlite3_errmsg(handle)))
      }
      defer { sqlite3_finalize(statement) }
      var result: [String] = []
      while sqlite3_step(statement) == SQLITE_ROW {
        result.append(
          (0..<sqlite3_column_count(statement)).map { column in
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "NULL"
          }.joined(separator: "|"))
      }
      return result
    }
    var dump: [String: [String]] = [:]
    for table in try lines(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
    where names?.contains(table) ?? true {
      // A later migration may add columns; the old ones are what must not change.
      let kept = columns?[table]?.map { "\"\($0)\"" }.joined(separator: ", ") ?? "*"
      dump[table] = try lines("SELECT \(kept) FROM \"\(table)\"").sorted()
    }
    return dump
  }

  private func columns(of path: URL, tables: some Sequence<String>) throws -> [String: [String]] {
    let raw = try RawDatabase(path: path)
    var found: [String: [String]] = [:]
    for table in tables {
      found[table] = try raw.text(
        "SELECT group_concat(name) FROM pragma_table_info('\(table)')"
      ).split(separator: ",").map(String.init)
    }
    return found
  }

  @Test(arguments: released)
  func test_upgrade_keepsEveryRowAndLeavesAConsistentStore(name: String) throws {
    let scratch = try copy(of: name)
    let before = try rows(of: scratch.storePath)
    #expect(before["principals"]?.isEmpty == false, "\(name): the fixture holds principals")
    #expect(before["messages"]?.isEmpty == false, "\(name): the fixture holds messages")

    let columns = try columns(of: scratch.storePath, tables: before.keys)

    let store = try open(scratch)
    let raw = try RawDatabase(path: scratch.storePath)
    var after = try rows(
      of: scratch.storePath, tables: Set(before.keys).union(["program_credentials"]),
      columns: columns)
    // Schema 13 moved the observer's rows, column for column, to the table of the programs.
    if before["observer_credential"] != nil {
      after["observer_credential"] = after["program_credentials"]
    }

    #expect(try store.schemaVersion() == 14, "\(name): the current schema")
    for (table, expected) in before where table != "presence" {
      // Migrations 7 to 10 reshape tables of the older stores, so only the count must agree there;
      // the stores of 0.2.0 and later are already at schema 10 or later and must not change a row.
      if ["schema-10", "schema-11", "schema-12", "schema-13"].contains(name) {
        #expect(after[table] == expected, "\(name): the rows of \(table) are unchanged")
      } else if table != "read_grants" {
        // The migrations that introduced read grants give the head of a family its grant, so the
        // count of that one table grows; the end-to-end upgrade test checks that grant.
        #expect(after[table]?.count == expected.count, "\(name): the row count of \(table)")
      }
    }
    #expect(
      try raw.integer("SELECT count(*) FROM pragma_foreign_key_check") == 0,
      "\(name): no foreign key is broken")
    #expect(try raw.text("PRAGMA integrity_check") == "ok", "\(name): the file is sound")
    #expect(try raw.integer("SELECT count(*) FROM presence") == 0, "\(name): presence is empty")
  }

  @Test(arguments: released)
  func test_upgrade_givesEveryMessageAndAcknowledgementItsPosition(name: String) throws {
    let scratch = try copy(of: name)
    _ = try open(scratch)
    let raw = try RawDatabase(path: scratch.storePath)

    #expect(
      try raw.integer("SELECT count(*) FROM events")
        == raw.integer("SELECT count(*) FROM messages")
        + raw.integer("SELECT count(*) FROM deliveries WHERE state = 'acknowledged'"),
      "\(name): one event per message and one per acknowledgement")
    #expect(
      try raw.integer(
        """
        SELECT count(*) FROM events a JOIN events m
          ON m.message_seq = a.message_seq AND m.kind = 'message'
        WHERE a.kind = 'acknowledged' AND a.position < m.position
        """) == 0, "\(name): no acknowledgement comes before its message")
  }

  /// The store of 0.3.0 holds one of each thing an owner sets up, so that "unchanged" says
  /// something about every one of them.
  @Test(arguments: [
    "principals", "credentials", "send_rules", "read_grants", "settings_values", "messages",
  ])
  func test_fixtureOfSchema11_holdsWhatTheUpgradeMustKeep(table: String) throws {
    let scratch = try copy(of: "schema-11")

    let held = try rows(of: scratch.storePath)

    #expect(held[table]?.isEmpty == false, "\(table): the fixture holds a row")
  }

  @Test(arguments: released)
  func test_upgrade_keepsTheOrderOfMailAndOfAcknowledgements(name: String) throws {
    let scratch = try copy(of: name)
    _ = try open(scratch)
    let raw = try RawDatabase(path: scratch.storePath)

    #expect(
      try raw.integer(
        """
        SELECT count(*) FROM events a JOIN events b
          ON a.kind = 'message' AND b.kind = 'message'
          AND a.message_seq < b.message_seq AND a.position > b.position
        """) == 0, "\(name): mail keeps the order in which it was sent")
    #expect(
      try raw.integer(
        """
        SELECT count(*) FROM events a
          JOIN deliveries x ON x.message_seq = a.message_seq AND x.recipient = a.recipient
          JOIN events b ON b.kind = 'acknowledged'
          JOIN deliveries y ON y.message_seq = b.message_seq AND y.recipient = b.recipient
        WHERE a.kind = 'acknowledged' AND x.acknowledged_at_ms < y.acknowledged_at_ms
          AND a.position > b.position
        """) == 0, "\(name): acknowledgements keep the order in which they were made")
  }

  @Test func test_upgrade_ofSchema11_whenMigration12Fails_leavesSchema11AndTheDataAlone() throws {
    let scratch = try copy(of: "schema-11")
    let before = try rows(of: scratch.storePath)
    let twelve = try #require(SchemaMigrations.all.first { $0.version == 12 })
    let broken = Migration(
      version: 12, statements: twelve.statements + ["INSERT INTO no_such_table VALUES (1)"])

    #expect(throws: (any Error).self) {
      try open(scratch, Array(SchemaMigrations.all.prefix(11)) + [broken])
    }
    let raw = try RawDatabase(path: scratch.storePath)

    #expect(try raw.integer("PRAGMA user_version") == 11, "the store is still schema 11")
    #expect(try raw.tableExists("events") == false, "no table of migration 12 is left")
    #expect(try rows(of: scratch.storePath) == before, "no row changed")
    #expect(try open(scratch).schemaVersion() == 14, "the real migration still applies after it")
  }

  /// Every pending letter of the fixture gets a rule that covers it, so that only its unknown depth
  /// keeps it from counting; with a depth the same letters count.
  @Test(arguments: ["schema-12", "schema-13"])
  func test_mailStoredBeforeSchema14_startsNobody(name: String) throws {
    let scratch = try copy(of: name)
    let store = try open(scratch)
    let raw = try RawDatabase(path: scratch.storePath)
    try raw.execute("DELETE FROM start_rules")
    try raw.execute(
      """
      INSERT INTO start_rules (agent, source_kind, source, kind, created_at_ms, after_seq)
      SELECT DISTINCT d.recipient, 'principal', m.sender, 'wake', 0, 0 FROM deliveries d
      JOIN messages m ON m.seq = d.message_seq
      WHERE d.state = 'pending' AND d.recipient <> m.sender
      """)
    let rules = SQLiteStartRuleStore(store: store)
    let reach = StartReach(depth: 3, root: 6)

    let before = try rules.waiting(after: nil, limit: 10, within: reach)
    try raw.execute("DROP TRIGGER messages_are_immutable")
    try raw.execute("UPDATE messages SET depth = 0")
    let withADepth = try rules.waiting(after: nil, limit: 10, within: reach)

    #expect(before.isEmpty, "\(name): old mail is never a reason")
    #expect(!withADepth.isEmpty, "\(name): the letters and the rules are there to count")
  }

  @Test(arguments: released)
  func test_upgrade_openedAgain_changesNothing(name: String) throws {
    let scratch = try copy(of: name)
    _ = try open(scratch)
    let once = try rows(of: scratch.storePath)

    let store = try open(scratch)

    #expect(try store.schemaVersion() == 14, "\(name): still the current schema")
    #expect(try rows(of: scratch.storePath) == once, "\(name): a second open changes no row")
  }

  @Test func test_upgrade_ofSchema10_whenMigration11Fails_leavesSchema10AndTheDataAlone() throws {
    let scratch = try copy(of: "schema-10")
    let before = try rows(of: scratch.storePath)
    let eleven = try #require(SchemaMigrations.all.first { $0.version == 11 })
    let broken = Migration(
      version: 11, statements: eleven.statements + ["INSERT INTO no_such_table VALUES (1)"])

    #expect(throws: (any Error).self) {
      try open(scratch, Array(SchemaMigrations.all.prefix(10)) + [broken])
    }
    let raw = try RawDatabase(path: scratch.storePath)

    #expect(try raw.integer("PRAGMA user_version") == 10, "the store is still schema 10")
    #expect(try raw.tableExists("presence") == false, "no table of migration 11 is left")
    #expect(try rows(of: scratch.storePath) == before, "no row changed")
    #expect(try open(scratch).schemaVersion() == 14, "the real migration still applies after it")
  }
}

/// A store that a development build made before the `notify` column left migration 11. It reads as
/// schema 11 but its presence table differs from the one that ships.
@Suite struct EarlySchema11Tests {
  private static let earlyPresence = """
    CREATE TABLE presence (
      principal TEXT PRIMARY KEY REFERENCES principals (id),
      client TEXT NOT NULL, coverage TEXT NOT NULL,
      notify INTEGER NOT NULL CHECK (notify IN (0, 1)),
      session_id TEXT NOT NULL, state TEXT NOT NULL, turn TEXT NOT NULL,
      client_pid INTEGER, client_pid_start_ms INTEGER, reported_at_ms INTEGER NOT NULL
    ) WITHOUT ROWID
    """

  private func earlyStore() throws -> TemporaryDirectory {
    let scratch = try TemporaryDirectory()
    _ = try SQLiteStore.open(
      at: scratch.storePath, busyTimeoutMilliseconds: 1000,
      migrations: Array(SchemaMigrations.all.prefix(10)))
    let raw = try RawDatabase(path: scratch.storePath)
    try raw.execute(Self.earlyPresence)
    try raw.execute("PRAGMA user_version = 11")
    return scratch
  }

  @Test func test_openingAStoreOfTheEarlyForm_isRefusedAndLeavesItAlone() throws {
    let scratch = try earlyStore()

    #expect(throws: StoreError.self) {
      _ = try SQLiteStore.open(
        at: scratch.storePath, busyTimeoutMilliseconds: 1000, migrations: SchemaMigrations.all)
    }
    let raw = try RawDatabase(path: scratch.storePath)

    #expect(try raw.integer("PRAGMA user_version") == 11, "the file is not changed")
    #expect(
      try raw.integer("SELECT count(*) FROM pragma_table_info('presence') WHERE name = 'notify'")
        == 1,
      "the table is as the development build left it")
  }
}
