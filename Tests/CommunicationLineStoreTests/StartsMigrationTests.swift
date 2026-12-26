import CommunicationLineStore
import Foundation
import Testing

/// What schema 14 refuses by itself, whatever the code above it does.
@Suite struct StartsMigrationTests {
  private func open(_ scratch: TemporaryDirectory) throws -> RawDatabase {
    let store = try SQLiteStore.open(
      at: scratch.storePath, busyTimeoutMilliseconds: 1000, migrations: SchemaMigrations.all)
    store.close()
    let raw = try RawDatabase(path: scratch.storePath)
    try raw.execute(
      """
      INSERT INTO principals (id, family, role, display_name, enabled, created_at_ms)
      VALUES ('p1', 'F', 'agent', 'one', 1, 0)
      """)
    return raw
  }

  private func start(_ raw: RawDatabase, ended: String = "NULL", outcome: String = "NULL") throws {
    try raw.execute(
      """
      INSERT INTO starts
        (agent, kind, session_id, client_pid, client_pid_start_ms, reserved_at_ms, warmth,
         reserved_cents, depth, ended_at_ms, outcome)
      VALUES ('p1', 'wake', 's', 7, 1, 1, 'cold', 300, 0, \(ended), \(outcome))
      """)
  }

  @Test func test_anAgentHasAtMostOneOpenStart() throws {
    let scratch = try TemporaryDirectory()
    let raw = try open(scratch)
    try start(raw, ended: "2", outcome: "'turn_ended'")
    try start(raw)

    #expect(throws: (any Error).self, "a second open start") { try start(raw) }
  }

  @Test(arguments: [("2", "NULL"), ("NULL", "'turn_ended'"), ("2", "'timed_out'")])
  func test_anEndAndItsOutcomeComeTogether(ended: String, outcome: String) throws {
    let scratch = try TemporaryDirectory()
    let raw = try open(scratch)

    #expect(throws: (any Error).self, "\(ended), \(outcome)") {
      try start(raw, ended: ended, outcome: outcome)
    }
  }
}
