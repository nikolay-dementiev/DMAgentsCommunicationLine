import AgentMailTestSupport
import CryptoKit
import Foundation
import Testing

/// The file mailbox is one of the two supported transports, so the facade must leave a mailbox that
/// the reference wait and seen scripts of the file format still read and move correctly.
private enum Reference {
  static func fixture(_ name: String, file: String = #filePath) -> String {
    var url = URL(fileURLWithPath: file)
    for _ in 0..<2 { url.deleteLastPathComponent() }
    return url.appendingPathComponent("Fixtures/\(name)").path
  }

  static func environment(_ world: World, poll: String) -> [String: String] {
    [
      "PATH": "/usr/bin:/bin", "LC_ALL": "C", "HOME": world.home,
      "REFERENCE_MAILBOX": world.folder.file("box/MAILBOX.md"),
      "REFERENCE_STATE_DIR": world.folder.file("box"), "REFERENCE_POLL": poll,
    ]
  }

  static func start(_ name: String, arguments: [String], world: World, poll: String = "1") throws
    -> RunningProcess
  {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = [fixture(name)] + arguments
    process.environment = environment(world, poll: poll)
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    process.standardInput = FileHandle.nullDevice
    try process.run()
    return RunningProcess(process: process, out: out, err: err)
  }

  static func sha256(_ name: String) throws -> String {
    let data = try Data(contentsOf: URL(fileURLWithPath: fixture(name)))
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}

@Suite(.serialized, .timeLimit(.minutes(10))) struct ReferenceScriptsTests {
  @Test func theFixturesAreTheReferenceScripts() throws {
    #expect(
      try Reference.sha256("file-mailbox-wait.sh")
        == "17ce235d2b01c6b495a5d08f8aaf233a1690c9ffcf6a989ff9613ad1bf18f7bf",
      "the wait fixture is unchanged")
    #expect(
      try Reference.sha256("file-mailbox-seen.sh")
        == "d45e7617f9972c9676248c320764274b4a6c1bc43e68e660be313ca243caa173",
      "the seen fixture is unchanged")
  }

  @Test func theReferenceWaitAndSeenScriptsAgreeWithTheFacadeCursor() async throws {
    let world = try await World(bobMode: "file", aliceMode: "file")
    func sendToAlice(_ subject: String) async throws {
      let sent = try await world.run(
        [
          "--as", "bob", "send", "--to", "alice", "--tag", "INFO", "--subject", subject,
          "--body-file", "-",
        ], stdin: "body\n")
      #expect(sent.status == 0, "send exit 0: \(sent.stderr)")
    }
    func inboxSubjects() async throws -> [String] {
      let inbox = try await world.run(["--as", "alice", "--json", "inbox"])
      #expect(inbox.status == 0, "inbox exit 0: \(inbox.stderr)")
      let items = try #require(try inbox.json()["items"] as? [[String: Any]], "items")
      return items.compactMap { $0["subject"] as? String }
    }

    try await sendToAlice("first")
    let wake = try Reference.start("file-mailbox-wait.sh", arguments: ["ALPHA"], world: world)
    let wokenOutcome = await wake.outcomeOnExit()
    let woken = try #require(wokenOutcome, "the reference waiter sees the facade entry")
    #expect(woken.status == 0, "reference wait exits 0: \(woken.stderr)")
    #expect(woken.stdout.contains("MAIL for ALPHA:"), "the header is printed: \(woken.stdout)")
    #expect(woken.stdout.contains("first"), "the header carries the subject: \(woken.stdout)")

    let first = try await #require(
      try world.run(["--as", "alice", "--json", "inbox"]).json()["items"] as? [[String: Any]],
      "items"
    ).first
    let mailID = try #require(first?["key"] as? String, "the Mail-Id of the first entry")
    await #expect(try world.run(["--as", "alice", "ack", mailID]).status == 0, "ack exit 0")
    let cursor = world.folder.read("box/ALPHA.seen") ?? ""
    #expect(
      Int(cursor.trimmingCharacters(in: .whitespacesAndNewlines)) != nil,
      "the facade cursor is a bare line number: \(cursor)")

    let quiet = try Reference.start("file-mailbox-wait.sh", arguments: ["ALPHA"], world: world)
    try await Task.sleep(for: .seconds(3))
    #expect(quiet.isRunning, "after the facade ack the reference waiter has nothing to report")
    quiet.terminate()
    _ = await quiet.finish()

    try await sendToAlice("second")
    let seen = try Reference.start("file-mailbox-seen.sh", arguments: ["ALPHA"], world: world)
    let markedOutcome = await seen.outcomeOnExit()
    let marked = try #require(markedOutcome, "the seen script ends")
    #expect(marked.status == 0, "seen exits 0: \(marked.stderr)")
    #expect(
      try await inboxSubjects().isEmpty, "the facade shows nothing up to the line the script marked"
    )

    try await sendToAlice("third")
    #expect(try await inboxSubjects() == ["third"], "a later entry is still shown")
  }
}
