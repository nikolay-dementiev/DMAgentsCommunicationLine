import Foundation
import Testing

/// A whole store made by an earlier revision, opened by the current service. The stores under
/// `Fixtures/upgrade` were written by the code of the revision in their name, through real commands;
/// `Fixtures/upgrade/make-upgrade-store.py` makes one. A release that adds a schema version adds
/// its fixture to `fixtures` and moves `currentSchema`.
@Suite struct UpgradeEndToEndTests {
  /// The schema version of the current code.
  private static let currentSchema = 14
  private static let fixtures = [
    "schema-6", "schema-9", "schema-10", "schema-11", "schema-12", "schema-13",
  ]

  private struct Manifest: Decodable {
    let schema_version: Int
    let principals: [String: String]
    let observer: Bool
    let messages: [String: String]
    let acknowledged: [String]
    let pending: [String: [String]]
    let subjects: [String: String]
    /// The Mail-Ids that senders chose; absent for a revision that had none to choose.
    let mail_ids: [String: String]?
  }

  /// The fixture copied to a short temporary folder, with the modes a real store has (git keeps
  /// only the executable bit).
  private struct Copy: @unchecked Sendable {
    let folder = ShortFolder()
    let manifest: Manifest
    var store: String { folder.path + "/store" }
    var database: String { store + "/commline.sqlite" }
    func token(_ name: String) -> String { folder.path + "/tokens/\(name).token" }

    init(_ name: String) throws {
      let source = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/upgrade/\(name)")
      try FileManager.default.createDirectory(
        at: folder.url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      for part in ["store", "tokens"] {
        try FileManager.default.copyItem(
          at: source.appendingPathComponent(part), to: folder.url.appendingPathComponent(part))
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o700], ofItemAtPath: folder.path + "/" + part)
      }
      for part in ["store", "tokens"] {
        for file in try FileManager.default.contentsOfDirectory(atPath: folder.path + "/" + part) {
          try FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: folder.path + "/\(part)/\(file)")
        }
      }
      manifest = try JSONDecoder().decode(
        Manifest.self, from: Data(contentsOf: source.appendingPathComponent("manifest.json")))
    }
  }

  private func run(_ copy: Copy, _ arguments: [String], as token: String? = nil) async throws
    -> (status: Int32, out: String, err: String)
  {
    try await offPool {
      var full = ["--store", copy.store]
      if let token { full += ["--token-file", copy.token(token)] }
      let child = try Child(try builtExecutable("commline"), full + arguments)
      guard let status = child.waitForExit() else {
        child.terminate()
        throw ProcessError.didNotStart("commline \(arguments) did not finish")
      }
      return (status, child.standardOutput.trimmingCharacters(in: .newlines), child.standardError)
    }
  }

  /// `table: row count` for every table, read from a private copy of the file so that reading it
  /// leaves no write-ahead log next to the fixture or the store under test.
  private func counts(of database: String) async throws -> [String: Int] {
    let scratch = ShortFolder()
    try FileManager.default.createDirectory(at: scratch.url, withIntermediateDirectories: true)
    let copy = scratch.path + "/copy.sqlite"
    try FileManager.default.copyItem(atPath: database, toPath: copy)
    let tables = try await sql(
      copy, "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name"
    )
    .split(separator: "\n").map(String.init).filter { !$0.hasPrefix("sqlite_") }
    var result: [String: Int] = [:]
    for table in tables {
      result[table] = Int(try await sql(copy, "SELECT count(*) FROM \"\(table)\"")) ?? -1
    }
    return result
  }

  private func sql(_ database: String, _ statement: String) async throws -> String {
    try await offPool {
      let child = try Child(URL(fileURLWithPath: "/usr/bin/sqlite3"), [database, statement])
      guard child.waitForExit() == 0 else {
        throw ProcessError.didNotStart("sqlite3 failed: \(child.standardError)")
      }
      return child.standardOutput.trimmingCharacters(in: .newlines)
    }
  }

  /// Starts the service on the copied store and waits until it accepts clients.
  private func startService(_ copy: Copy) async throws -> Child {
    let child = try Child(try builtExecutable("commline-service"), [copy.store])
    let socket = copy.store + "/commline.sock"
    let up = await offPool {
      let deadline = Date().addingTimeInterval(hangGuard)
      while !socketAccepts(socket), child.isRunning, Date() < deadline { pause(milliseconds: 20) }
      return socketAccepts(socket)
    }
    try #require(up, "the service opened the old store: \(child.standardError)")
    return child
  }

  @Test(arguments: fixtures)
  func test_oldStore_isOpenedAndKeepsEverything(name: String) async throws {
    let copy = try Copy(name)
    let manifest = copy.manifest
    let before = try await counts(of: copy.database)

    let service = try await startService(copy)
    defer { service.terminate() }

    // Principals, credentials and the settings survived, and the old tokens still authenticate.
    for (agent, id) in manifest.principals {
      let who = try await run(copy, ["whoami"], as: agent)
      #expect(who.status == 0, "\(agent): the old token is accepted: \(who.err)")
      #expect(who.out.contains("id: \(id)\n"), "\(agent): the same principal: \(who.out)")
      let expected = manifest.pending[agent]?.count ?? -1
      #expect(
        who.out.contains("pending: \(expected)\n"),
        "\(agent): the kept pending count agrees with the pending deliveries: \(who.out)")
    }
    let owner = try await run(copy, ["principal", "list"], as: "owner")
    #expect(owner.status == 0, "the old owner token is accepted: \(owner.err)")
    for id in manifest.principals.values {
      #expect(owner.out.contains(id), "principal \(id) is listed: \(owner.out)")
    }
    let setting = try await run(copy, ["setting", "get", "messaging.wait"], as: "alice")
    #expect(setting.out.contains("30"), "the stored setting still applies: \(setting.out)")

    // Pending stays pending, acknowledged stays acknowledged, and acknowledging works.
    let inbox = try await run(copy, ["inbox", "--all"], as: "bob")
    let waiting = try #require(manifest.pending["bob"]?.first, "bob has one pending message")
    let waitingID = try #require(manifest.messages[waiting], "its id")
    #expect(inbox.out.contains(waitingID), "the pending message is in the inbox: \(inbox.out)")
    for acknowledged in manifest.acknowledged {
      let id = try #require(manifest.messages[acknowledged], "its id")
      #expect(!inbox.out.contains(id), "\(acknowledged) is not pending again: \(inbox.out)")
    }
    let read = try await run(copy, ["read", waitingID], as: "bob")
    #expect(
      read.out.contains("Subject: \(manifest.subjects[waiting] ?? "")"), "the subject: \(read.out)")
    // A store of schema 9 or later holds a Mail-Id that its sender chose; it must come through.
    let chosen = manifest.mail_ids?[waiting]
    if manifest.schema_version >= 9 {
      #expect(chosen != nil && chosen != waitingID, "the fixture has a Mail-Id of its own")
    }
    let mailID = chosen ?? waitingID
    #expect(read.out.contains("Mail-Id: \(mailID)"), "the Mail-Id is kept: \(read.out)")
    let acknowledge = try await run(copy, ["acknowledge", waitingID], as: "bob")
    #expect(acknowledge.status == 0, "acknowledging an old delivery works: \(acknowledge.err)")
    let afterAck = try await run(copy, ["whoami"], as: "bob")
    #expect(afterAck.out.contains("pending: 0\n"), "the kept count went down: \(afterAck.out)")

    // New mail on the old store: the counter moves with a send, and a Mail-Id can be given.
    let sent = try await run(
      copy,
      [
        "send", "--to", try #require(manifest.principals["bob"], "bob"), "--subject", "after",
        "--body", "sent after the upgrade", "--mail-id", "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
      ], as: "alice")
    #expect(sent.status == 0, "a send on the upgraded store works: \(sent.err)")
    let again = try await run(copy, ["whoami"], as: "bob")
    #expect(again.out.contains("pending: 1\n"), "the kept count went up: \(again.out)")

    // The observer token: an old one still works, and one can be issued where there was none.
    if manifest.observer {
      let listed = try await run(copy, ["principal", "list", "--family", "fam"], as: "observer")
      #expect(listed.status == 0, "the old observer token is accepted: \(listed.err)")
    } else {
      let issued = try await run(
        copy, ["observer", "issue", "--token-out", copy.folder.path + "/new-observer.token"],
        as: "owner")
      #expect(
        issued.status == 0, "an observer token can be issued after the upgrade: \(issued.err)")
    }

    // What the lead of the old store could read is now a grant of its own.
    // A store of schema 10 was made after that migration: its lead holds a grant only when one was given.
    let lead = try #require(manifest.principals["lead"], "the fixture has a lead")
    let leadGetsAGrant = manifest.schema_version < 10
    if leadGetsAGrant {
      let readByLead = try await run(copy, ["read", waitingID], as: "lead")
      #expect(readByLead.status == 0, "the lead still reads its family's mail: \(readByLead.err)")
    }

    service.terminate()
    _ = await service.waitForExit()
    let grant = """
      SELECT count(*) FROM read_grants WHERE reader = '\(lead)' AND target_kind = 'family' \
      AND target = 'fam' AND revoked_at_ms IS NULL AND expires_at_ms IS NULL
      """
    if leadGetsAGrant {
      #expect(try await sql(copy.database, grant) == "1", "the grant of the lead")
    }
    let after = try await counts(of: copy.database)
    for table in ["principals", "credentials", "messages", "deliveries", "send_rules"] {
      let expected = before[table] ?? -1
      let found = after[table] ?? -2
      #expect(
        found == expected + (table == "messages" || table == "deliveries" ? 1 : 0),
        "\(table): the rows of the old store are all there (before \(expected), after \(found))")
    }
    #expect(
      try await sql(copy.database, "PRAGMA user_version") == "\(Self.currentSchema)",
      "the file carries the current schema version")
    #expect(manifest.schema_version <= Self.currentSchema, "the fixture is not from the future")
  }
}
