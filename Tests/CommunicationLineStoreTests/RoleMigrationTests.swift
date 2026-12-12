import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// Schema version 10: a role is a free label, and what a `head` could read is a grant.
@Suite struct RoleMigrationTests {
  private struct Seeded {
    let id: String
    let family: String
    let role: String
    let enabled: Bool
    var isLead: Bool { role == "head" }
  }

  private static let principals = [
    Seeded(id: "a-head", family: "alpha", role: "head", enabled: true),
    Seeded(id: "a-one", family: "alpha", role: "agent", enabled: true),
    Seeded(id: "b-head", family: "beta", role: "head", enabled: false),
    Seeded(id: "b-one", family: "beta", role: "agent", enabled: true),
    Seeded(id: "c-head", family: "gamma", role: "head", enabled: true),
    Seeded(id: "c-second", family: "gamma", role: "head", enabled: true),
    Seeded(id: "c-one", family: "gamma", role: "agent", enabled: true),
  ]

  /// A store at `version` with every kind of row that version has.
  private func seed(_ scratch: TemporaryDirectory, version: Int) throws -> RawDatabase {
    _ = try SQLiteStore.open(
      at: scratch.storePath, busyTimeoutMilliseconds: 1000,
      migrations: Array(SchemaMigrations.all.prefix(version)))
    let raw = try RawDatabase(path: scratch.storePath)
    try raw.execute("PRAGMA foreign_keys = ON")
    try raw.execute(
      """
      INSERT INTO settings_values (key, scope, subject, value)
      VALUES ('limits.connections', 'global', '', '10')
      """)
    for (index, one) in Self.principals.enumerated() {
      try raw.execute(
        """
        INSERT INTO principals (id, family, role, display_name, enabled, created_at_ms)
        VALUES ('\(one.id)', '\(one.family)', '\(one.role)', '\(one.id)',
                \(one.enabled ? 1 : 0), \(1000 + index))
        """)
      try raw.execute(
        """
        INSERT INTO credentials (digest, kind, principal_id, issued_at_ms)
        VALUES ('\(String(repeating: "\(index)", count: 64))', 'principal', '\(one.id)', 1)
        """)
    }
    try raw.execute(
      """
      INSERT INTO read_grants
        (reader_kind, reader, target_kind, target, expires_at_ms, created_at_ms, revoked_at_ms)
      VALUES ('principal', 'a-one', 'family', 'beta', NULL, 1, NULL),
             ('principal', 'b-one', 'global', '', NULL, 1, 2),
             ('family', 'gamma', 'principal', 'a-one', 3, 1, NULL),
             ('principal', 'a-head', 'family', 'alpha', NULL, 1, 2),
             ('principal', 'c-head', 'family', 'gamma', 3, 1, NULL);
      INSERT INTO send_rules (from_family, to_family, created_at_ms) VALUES ('alpha', 'beta', 1)
      """)
    guard version >= 3 else { return raw }
    let extraColumn = version >= 9 ? ", mail_id" : ""
    for (index, sender) in ["a-one", "b-one", "c-one"].enumerated() {
      let extraValue = version >= 9 ? ", 'm\(index)'" : ""
      try raw.execute(
        """
        INSERT INTO messages (id, sender, subject, body, created_at_ms\(extraColumn))
        VALUES ('m\(index)', '\(sender)', 's', 'b', 0\(extraValue));
        INSERT INTO deliveries (message_seq, recipient, state, acknowledged_at_ms)
        VALUES (\(index + 1), 'a-head', 'pending', NULL),
               (\(index + 1), 'c-second', 'acknowledged', 5)
        """)
    }
    return raw
  }

  private func upgrade(_ scratch: TemporaryDirectory) throws -> SQLiteStore {
    try SQLiteStore.open(
      at: scratch.storePath, busyTimeoutMilliseconds: 1000, migrations: SchemaMigrations.all)
  }

  private func counts(_ raw: RawDatabase, of tables: [String]) throws -> [String: Int] {
    var counts: [String: Int] = [:]
    for table in tables { counts[table] = try raw.integer("SELECT count(*) FROM \(table)") }
    return counts
  }

  private func tables(_ raw: RawDatabase) throws -> [String] {
    try raw.text(
      """
      SELECT group_concat(name, ' ') FROM sqlite_master
      WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
      """
    ).split(separator: " ").map(String.init)
  }

  private func labels(_ raw: RawDatabase) throws -> String {
    try raw.text(
      """
      SELECT group_concat(line, ';') FROM
      (SELECT id || ':' || family || ':' || role || ':' || enabled AS line
       FROM principals ORDER BY id)
      """)
  }

  @Test(arguments: 2...9)
  func test_migrating_keepsEveryRowAndLabelAndAddsOneGrantPerLead(from version: Int) throws {
    let scratch = try TemporaryDirectory()
    let raw = try seed(scratch, version: version)
    let before = try counts(raw, of: tables(raw))
    let oldLabels = try labels(raw)

    let store = try upgrade(scratch)

    #expect(try store.schemaVersion() == 10, "from \(version): the latest version")
    var expected = before
    let leads = Self.principals.filter(\.isLead)
    expected["read_grants", default: 0] += leads.count
    #expect(try counts(raw, of: Array(before.keys)) == expected, "from \(version): rows")
    #expect(try labels(raw) == oldLabels, "from \(version): every label kept")
    for lead in leads {
      let own = try raw.integer(
        """
        SELECT count(*) FROM read_grants g JOIN principals p ON p.id = g.reader
        WHERE g.reader_kind = 'principal' AND g.reader = '\(lead.id)' AND g.target_kind = 'family'
          AND g.target = '\(lead.family)' AND g.expires_at_ms IS NULL AND g.revoked_at_ms IS NULL
          AND g.created_at_ms = p.created_at_ms
        """)
      #expect(own == 1, "from \(version): the grant of \(lead.id)")
    }
    #expect(
      try raw.integer("SELECT count(*) FROM pragma_foreign_key_check") == 0,
      "from \(version): foreign keys")
    #expect(try raw.text("PRAGMA integrity_check") == "ok", "from \(version): integrity")
    for change in ["id = 'x'", "family = 'x'", "role = 'x'", "role = NULL"] {
      #expect(throws: RawDatabaseError.self, "from \(version): \(change) is refused") {
        try raw.execute("UPDATE principals SET \(change) WHERE id = 'a-head'")
      }
    }
    #expect(throws: RawDatabaseError.self, "from \(version): an empty label") {
      try raw.execute(
        """
        INSERT INTO principals (id, family, role, display_name, enabled, created_at_ms)
        VALUES ('new', 'alpha', '', 'new', 1, 0)
        """)
    }
  }

  /// The rule of version 9, written out: the parties, the lead of the family, then the grants.
  private func couldRead(
    _ reader: Seeded, sender: Seeded, recipient: Seeded, grants: [ReadGrant], now: Date
  ) -> Bool {
    guard reader.enabled else { return false }
    if reader.id == sender.id || reader.id == recipient.id { return true }
    if reader.isLead && reader.family == sender.family { return true }
    return grants.contains { grant in
      if grant.isRevoked { return false }
      if let expiry = grant.expiresAt, expiry <= now { return false }
      switch grant.reader {
      case .principal(let id): if id.rawValue != reader.id { return false }
      case .family(let family): if family != reader.family { return false }
      }
      switch grant.target {
      case .global: return true
      case .family(let family): return family == sender.family
      case .principal(let id): return id.rawValue == sender.id || id.rawValue == recipient.id
      }
    }
  }

  @Test func test_afterMigrating_everyPrincipalReadsExactlyWhatItReadBefore() throws {
    let scratch = try TemporaryDirectory()
    _ = try seed(scratch, version: 9)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let oldStore = try SQLiteStore.open(
      at: scratch.storePath, busyTimeoutMilliseconds: 1000,
      migrations: Array(SchemaMigrations.all.prefix(9)))
    let oldGrants = try SQLiteRightsStore(store: oldStore).readGrants().map(\.grant)

    let store = try upgrade(scratch)
    let identities = SQLiteIdentityStore(store: store)
    let grants = try SQLiteRightsStore(store: store).readGrants().map(\.grant)

    for reader in Self.principals {
      let principal = try #require(try identities.principal(id: PrincipalID(reader.id)))
      for sender in Self.principals {
        for recipient in Self.principals {
          let meta = MessageMeta(
            sender: PrincipalID(sender.id), recipients: [PrincipalID(recipient.id)],
            family: sender.family)
          let before = couldRead(
            reader, sender: sender, recipient: recipient, grants: oldGrants, now: now)
          let after = AccessPolicy.canRead(
            principal: principal, meta: meta, grants: grants, now: now)
          #expect(after == before, "\(reader.id) on \(sender.id) to \(recipient.id)")
        }
      }
    }
  }

  @Test func test_aMigrationThatFails_leavesVersionNineAndTheDataUntouched() throws {
    let scratch = try TemporaryDirectory()
    let raw = try seed(scratch, version: 9)
    let before = try counts(raw, of: tables(raw))
    let oldLabels = try labels(raw)
    let ten = try #require(SchemaMigrations.all.first { $0.version == 10 })
    let broken = Migration(
      version: 10, statements: ten.statements + ["INSERT INTO no_such_table VALUES (1)"])

    #expect(throws: (any Error).self) {
      try SQLiteStore.open(
        at: scratch.storePath, busyTimeoutMilliseconds: 1000,
        migrations: Array(SchemaMigrations.all.prefix(9)) + [broken])
    }

    #expect(try raw.integer("PRAGMA user_version") == 9, "still version 9")
    #expect(try counts(raw, of: Array(before.keys)) == before, "no row added or lost")
    #expect(try labels(raw) == oldLabels, "the column is as it was")
    #expect(throws: RawDatabaseError.self, "the old check is still there") {
      try raw.execute(
        """
        INSERT INTO principals (id, family, role, display_name, enabled, created_at_ms)
        VALUES ('new', 'alpha', 'lead', 'new', 1, 0)
        """)
    }
  }

  @Test func test_openingAMigratedStoreAgain_changesNothing() throws {
    let scratch = try TemporaryDirectory()
    let raw = try seed(scratch, version: 9)
    _ = try upgrade(scratch)
    let after = try counts(raw, of: tables(raw))
    let afterLabels = try labels(raw)

    _ = try upgrade(scratch)

    #expect(try raw.integer("PRAGMA user_version") == 10, "version 10")
    #expect(try counts(raw, of: Array(after.keys)) == after, "no second grant")
    #expect(try labels(raw) == afterLabels, "labels")
  }
}
