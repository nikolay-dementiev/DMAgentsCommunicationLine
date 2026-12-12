import CommunicationLineStore
import Foundation
import Testing

/// Schema version 9: every message has a Mail-Id, unique per sender.
@Suite struct MailIDSchemaTests {
  private func openAtLatest(_ scratch: TemporaryDirectory) throws -> RawDatabase {
    _ = try SQLiteStore.open(
      at: scratch.storePath, busyTimeoutMilliseconds: 1000, migrations: SchemaMigrations.all)
    let raw = try RawDatabase(path: scratch.storePath)
    try raw.execute("PRAGMA foreign_keys = ON")
    return raw
  }

  private func seedPrincipals(_ raw: RawDatabase) throws {
    try raw.execute(
      """
      INSERT INTO principals (id, family, role, display_name, enabled, created_at_ms)
      VALUES ('p1', 'f', 'agent', 'one', 1, 0), ('p2', 'f', 'agent', 'two', 1, 0)
      """)
  }

  @Test func test_theMailIDStep_isVersionNine() {
    #expect(SchemaMigrations.all[8].version == 9, "the Mail-Id is schema version 9")
  }

  @Test func test_migratingFromEveryVersionThatHasMessages_givesEachOldMessageItsOwnIDAsMailID()
    throws
  {
    for released in 3...8 {
      let scratch = try TemporaryDirectory()
      _ = try SQLiteStore.open(
        at: scratch.storePath, busyTimeoutMilliseconds: 1000,
        migrations: Array(SchemaMigrations.all.prefix(released)))
      let raw = try RawDatabase(path: scratch.storePath)
      try seedPrincipals(raw)
      try raw.execute(
        """
        INSERT INTO messages (id, sender, subject, body, created_at_ms)
        VALUES ('m1', 'p2', 's', 'b', 0), ('m2', 'p2', 's', 'b', 0), ('m3', 'p1', 's', 'b', 0);
        INSERT INTO deliveries (message_seq, recipient, state, acknowledged_at_ms)
        VALUES (1, 'p1', 'pending', NULL), (2, 'p1', 'acknowledged', 5), (3, 'p2', 'pending', NULL)
        """)

      _ = try SQLiteStore.open(
        at: scratch.storePath, busyTimeoutMilliseconds: 1000, migrations: SchemaMigrations.all)

      #expect(
        try raw.integer("SELECT count(*) FROM messages") == 3, "from \(released): no row lost")
      #expect(
        try raw.integer("SELECT count(*) FROM messages WHERE mail_id = id") == 3,
        "from \(released): every old message has its own id as Mail-Id")
      #expect(
        try raw.integer("SELECT count(*) FROM deliveries") == 3,
        "from \(released): no delivery lost")
      let kept = """
        SELECT count(*) FROM sqlite_master WHERE type = 'trigger' AND name IN \
        ('messages_are_immutable', 'messages_cannot_be_replaced', \
        'deliveries_pending_cannot_be_deleted', 'deliveries_acknowledged_is_final')
        """
      #expect(
        try raw.integer(kept) == 4,
        "from \(released): the message and delivery triggers are still there")
    }
  }

  @Test func test_aMessageWithoutAMailID_isRefused() throws {
    let scratch = try TemporaryDirectory()
    let raw = try openAtLatest(scratch)
    try seedPrincipals(raw)

    #expect(throws: RawDatabaseError.self, "no Mail-Id") {
      try raw.execute(
        """
        INSERT INTO messages (id, sender, subject, body, created_at_ms)
        VALUES ('m1', 'p1', 's', 'b', 0)
        """)
    }
    #expect(throws: RawDatabaseError.self, "an empty Mail-Id") {
      try raw.execute(
        """
        INSERT INTO messages (id, sender, mail_id, subject, body, created_at_ms)
        VALUES ('m1', 'p1', '', 's', 'b', 0)
        """)
    }
    #expect(try raw.integer("SELECT count(*) FROM messages") == 0, "nothing was stored")
  }

  @Test func test_aSecondMessageOfTheSameSenderWithTheSameMailID_isRefused() throws {
    let scratch = try TemporaryDirectory()
    let raw = try openAtLatest(scratch)
    try seedPrincipals(raw)
    try raw.execute(
      """
      INSERT INTO messages (id, sender, mail_id, subject, body, created_at_ms)
      VALUES ('m1', 'p1', 'x', 's', 'b', 0)
      """)

    #expect(throws: RawDatabaseError.self) {
      try raw.execute(
        """
        INSERT INTO messages (id, sender, mail_id, subject, body, created_at_ms)
        VALUES ('m2', 'p1', 'x', 's', 'b', 0)
        """)
    }
    #expect(try raw.integer("SELECT count(*) FROM messages") == 1, "only the first is stored")
  }

  @Test func test_twoSendersMayUseTheSameMailID() throws {
    let scratch = try TemporaryDirectory()
    let raw = try openAtLatest(scratch)
    try seedPrincipals(raw)

    try raw.execute(
      """
      INSERT INTO messages (id, sender, mail_id, subject, body, created_at_ms)
      VALUES ('m1', 'p1', 'x', 's', 'b', 0), ('m2', 'p2', 'x', 's', 'b', 0)
      """)

    #expect(try raw.integer("SELECT count(*) FROM messages") == 2, "both senders keep it")
  }

  @Test func test_aStoredMessage_stillCannotBeRewritten() throws {
    let scratch = try TemporaryDirectory()
    let raw = try openAtLatest(scratch)
    try seedPrincipals(raw)
    try raw.execute(
      """
      INSERT INTO messages (id, sender, mail_id, subject, body, created_at_ms)
      VALUES ('m1', 'p1', 'x', 's', 'b', 0)
      """)

    #expect(throws: RawDatabaseError.self, "the Mail-Id is immutable") {
      try raw.execute("UPDATE messages SET mail_id = 'y' WHERE id = 'm1'")
    }
    #expect(throws: RawDatabaseError.self, "so is every other column") {
      try raw.execute("UPDATE messages SET subject = 'z' WHERE id = 'm1'")
    }
  }
}
