import CommunicationLineStore
import Foundation
import Testing

/// Schema version 12 gives every stored message and every acknowledgement a position, once.
@Suite struct EventsMigrationTests {
  private func open(_ scratch: TemporaryDirectory, _ migrations: [Migration]) throws -> SQLiteStore
  {
    try SQLiteStore.open(
      at: scratch.storePath, busyTimeoutMilliseconds: 1000, migrations: migrations)
  }

  /// A store at version 11 with three principals and the given mail already in it.
  private func seeded(_ scratch: TemporaryDirectory, _ mail: String = "") throws -> RawDatabase {
    _ = try open(scratch, Array(SchemaMigrations.all.prefix(11)))
    let raw = try RawDatabase(path: scratch.storePath)
    try raw.execute(
      """
      INSERT INTO principals (id, family, role, display_name, enabled, created_at_ms)
      VALUES ('a', 'alpha', 'head', 'a', 1, 1), ('bob', 'alpha', 'agent', 'bob', 1, 2),
             ('carol', 'alpha', 'agent', 'carol', 1, 3);
      """ + mail)
    return raw
  }

  private func message(_ seq: Int, at created: Int, to recipients: [String]) -> String {
    let rows = recipients.map { "(\(seq), '\($0)', 'pending', NULL)" }.joined(separator: ", ")
    return """
      INSERT INTO messages (seq, id, sender, mail_id, subject, body, created_at_ms)
      VALUES (\(seq), 'm\(seq)', 'a', 'm\(seq)', 's', 'b', \(created));
      INSERT INTO deliveries (message_seq, recipient, state, acknowledged_at_ms) VALUES \(rows);

      """
  }

  private func acknowledge(_ seq: Int, by recipient: String, at time: Int) -> String {
    """
    UPDATE deliveries SET state = 'acknowledged', acknowledged_at_ms = \(time)
    WHERE message_seq = \(seq) AND recipient = '\(recipient)';

    """
  }

  private func order(_ raw: RawDatabase) throws -> String {
    try raw.text(
      """
      SELECT group_concat(kind || ':' || message_seq || ':' || ifnull(recipient, ''), ' ')
      FROM (SELECT * FROM events ORDER BY position)
      """)
  }

  @Test func test_migrating_placesMessagesInTheirOrderAndAcknowledgementsByTheirTime() throws {
    let scratch = try TemporaryDirectory()
    // m2 was sent while the clock stood behind m1; an acknowledgement at the very millisecond of the
    // send, one before its send, and one after a later message are all in the store.
    let raw = try seeded(
      scratch,
      message(1, at: 100, to: ["bob", "carol"]) + message(2, at: 90, to: ["bob"])
        + message(3, at: 200, to: ["bob"])
        + acknowledge(1, by: "bob", at: 100) + acknowledge(1, by: "carol", at: 120)
        + acknowledge(2, by: "bob", at: 50) + acknowledge(3, by: "bob", at: 150))

    let store = try open(scratch, SchemaMigrations.all)

    #expect(try store.schemaVersion() == 14, "the latest version")
    #expect(
      try order(raw)
        == "message:1: message:2: acknowledged:1:bob acknowledged:2:bob acknowledged:1:carol "
        + "message:3: acknowledged:3:bob",
      "messages in the order of their sequence, acknowledgements by their time, never before their message"
    )
    #expect(
      try raw.integer("SELECT min(position) FROM events") == 1, "positions start at one")
    #expect(
      try raw.integer("SELECT max(position) - count(*) FROM events") == 0, "and have no gap")
  }

  @Test func test_migrating_anEmptyStore_startsAtOne() throws {
    let scratch = try TemporaryDirectory()
    let raw = try seeded(scratch)

    _ = try open(scratch, SchemaMigrations.all)
    try raw.execute(message(1, at: 5, to: ["bob"]))

    #expect(try order(raw) == "message:1:", "the first event of an empty store")
    #expect(try raw.integer("SELECT position FROM events") == 1, "has position 1")
  }

  @Test func test_aMigrationThatFails_leavesVersionElevenWithoutTheTable() throws {
    let scratch = try TemporaryDirectory()
    let raw = try seeded(scratch, message(1, at: 100, to: ["bob"]))
    let twelve = try #require(SchemaMigrations.all.first { $0.version == 12 })
    let broken = Migration(
      version: 12, statements: twelve.statements + ["INSERT INTO no_such_table VALUES (1)"])

    #expect(throws: (any Error).self) {
      try open(scratch, Array(SchemaMigrations.all.prefix(11)) + [broken])
    }

    #expect(try raw.integer("PRAGMA user_version") == 11, "still version 11")
    #expect(try raw.tableExists("events") == false, "no table left behind")
    #expect(try raw.integer("SELECT count(*) FROM messages") == 1, "nothing lost")
    _ = try open(scratch, SchemaMigrations.all)
    #expect(try order(raw) == "message:1:", "and the next start migrates it")
  }

  @Test func test_newMail_getsItsPositionInTheStatementThatStoresIt() throws {
    let scratch = try TemporaryDirectory()
    let raw = try seeded(scratch)
    _ = try open(scratch, SchemaMigrations.all)

    try raw.execute(message(1, at: 10, to: ["bob", "carol"]))
    try raw.execute(acknowledge(1, by: "carol", at: 11))
    try raw.execute(acknowledge(1, by: "bob", at: 12))

    #expect(
      try order(raw) == "message:1: acknowledged:1:carol acknowledged:1:bob",
      "one row for a message with two recipients, one for each acknowledgement, in the order made")
  }

  @Test func test_deletedMail_takesItsEventsAway_andNoPositionIsGivenTwice() throws {
    let scratch = try TemporaryDirectory()
    let raw = try seeded(scratch)
    _ = try open(scratch, SchemaMigrations.all)
    try raw.execute(message(1, at: 10, to: ["bob"]) + acknowledge(1, by: "bob", at: 11))
    let highest = try raw.integer("SELECT max(position) FROM events")

    try raw.execute("DELETE FROM deliveries; DELETE FROM messages")
    try raw.execute(message(2, at: 12, to: ["bob"]))

    #expect(try raw.integer("SELECT count(*) FROM events WHERE message_seq = 1") == 0, "gone")
    #expect(
      try raw.integer("SELECT position FROM events") == highest + 1,
      "the next position is above the highest ever given, also after the newest was deleted")
  }

  @Test func test_theEventTable_refusesChangesOutsideTheTriggers() throws {
    let scratch = try TemporaryDirectory()
    let raw = try seeded(scratch, message(1, at: 10, to: ["bob"]))
    _ = try open(scratch, SchemaMigrations.all)

    #expect(throws: (any Error).self, "an update") {
      try raw.execute("UPDATE events SET message_seq = 9")
    }
    #expect(throws: (any Error).self, "a delete of an event whose message is stored") {
      try raw.execute("DELETE FROM events")
    }
    #expect(throws: (any Error).self, "an insert that names a stored position") {
      try raw.execute("INSERT INTO events (position, kind, message_seq) VALUES (1, 'message', 1)")
    }
    #expect(throws: (any Error).self, "a replace of a stored position") {
      try raw.execute(
        "INSERT OR REPLACE INTO events (position, kind, message_seq) VALUES (1, 'message', 1)")
    }
    try raw.execute(message(2, at: 11, to: ["bob"]))
    #expect(throws: (any Error).self, "an insert below a stored position") {
      try raw.execute(
        "INSERT INTO events (position, kind, message_seq) VALUES (-1, 'message', 1)")
    }
    #expect(try order(raw) == "message:1: message:2:", "nothing changed")
  }

  @Test func test_anExplicitPositionAboveTheHighest_onlyMakesAGap() throws {
    let scratch = try TemporaryDirectory()
    let raw = try seeded(scratch, message(1, at: 10, to: ["bob"]))
    _ = try open(scratch, SchemaMigrations.all)

    try raw.execute("INSERT INTO events (position, kind, message_seq) VALUES (500, 'message', 1)")
    try raw.execute(message(2, at: 11, to: ["bob"]))

    #expect(
      try raw.integer("SELECT max(position) FROM events") == 501,
      "the next position follows the jump: a gap, which the contract allows, and no reuse")
  }

  @Test func test_aStoreOfVersionTwelve_withoutItsTable_isRefused() throws {
    let scratch = try TemporaryDirectory()
    _ = try open(scratch, SchemaMigrations.all)
    let raw = try RawDatabase(path: scratch.storePath)
    try raw.execute("DROP TABLE events")

    #expect(throws: (any Error).self) { try open(scratch, SchemaMigrations.all) }
  }
}
