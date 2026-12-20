import CommunicationLineInstall
import Foundation
import Testing

/// The copy and the way back that `docs/install.md` describes, run with the commands of the page on a
/// temporary home with a real service. The page's lines that start a program of this package
/// (`commline uninstall`, `install`) are done through the installer of the world instead.
@Suite(.timeLimit(.minutes(10))) struct UpgradeCopyEndToEndTests {
  /// Each fenced block of the section as the one command a person pastes: its lines, joined.
  private func shellBlocks() throws -> [String] {
    let page = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("docs/install.md")
    let text = try String(contentsOf: page, encoding: .utf8)
    let section = try #require(
      text.components(separatedBy: "\n## ").first { $0.hasPrefix("Upgrade") }, "the Upgrade section"
    )
    let parts = section.components(separatedBy: "```")
    return stride(from: 1, to: parts.count, by: 2).map { index in
      parts[index].split(separator: "\n").map {
        String($0).trimmingCharacters(in: .whitespaces)
      }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
  }

  private func shell(_ line: String, home: String) async throws -> (status: Int32, out: String) {
    try await offPool {
      let child = try Child(
        URL(fileURLWithPath: "/usr/bin/env"), ["HOME=\(home)", "/bin/sh", "-c", line])
      guard let status = child.waitForExit() else {
        child.terminate()
        throw ProcessError.didNotStart("\(line) did not finish")
      }
      return (status, child.standardOutput.trimmingCharacters(in: .newlines))
    }
  }

  private func messageCount(in database: String, home: String) async throws -> String {
    try await shell("/usr/bin/sqlite3 '\(database)' 'SELECT count(*) FROM messages'", home: home)
      .out
  }

  @Test func test_theCopyOfThePage_keepsTheMailOfTheLog_andTheWayBackRestoresIt() async throws {
    let world = try InstalledWorld()
    _ = try await world.install()
    let alice = try await world.addAgent(family: "ops", name: "alice")
    let bob = try await world.addAgent(family: "ops", name: "bob")
    let first = try await world.run(
      ["send", "--to", bob.principalID, "--subject", "before", "--body", "text"],
      tokenFile: alice.tokenFile)
    #expect(first.status == 0, "the first message is sent: \(first.err)")
    let blocks = try shellBlocks()
    let copy = try #require(blocks.first, "the page's block that makes the copy")
    let back = try #require(blocks.dropFirst().first, "the page's block that goes back")
    let home = world.home.path

    // The copy, while the service runs and holds the message in its log.
    let made = try await shell(copy, home: home)
    #expect(made.status == 0, "the copy block -> \(made.out)")
    #expect(
      made.out.hasSuffix("ok\n11") || made.out.hasSuffix("ok\n12"), "the check line: \(made.out)")
    let backup = "\(home)/commline-backup/commline.sqlite"
    let copied = try Data(contentsOf: URL(fileURLWithPath: backup))
    #expect(try await messageCount(in: backup, home: home) == "1", "the copy holds the message")
    let mode = try FileManager.default.attributesOfItem(
      atPath: "\(home)/commline-backup")[.posixPermissions]
    #expect(mode as? Int == 0o700, "the folder of the copy is private")

    // Run again, as a person does after a doubtful upgrade: it stops and the copy is as it was.
    let again = try await shell(copy, home: home)
    #expect(again.status != 0, "a second run of the copy block fails")
    #expect(
      try Data(contentsOf: URL(fileURLWithPath: backup)) == copied,
      "the copy is byte for byte the same")

    // Mail after the copy, then the way back.
    let second = try await world.run(
      ["send", "--to", bob.principalID, "--subject", "after", "--body", "text"],
      tokenFile: alice.tokenFile)
    #expect(second.status == 0, "the second message is sent: \(second.err)")
    _ = try await world.uninstall(deleteData: false)
    let restoredRun = try await shell(back, home: home)
    #expect(restoredRun.status == 0, "the way-back block -> \(restoredRun.out)")
    let backAgain = try await shell(back, home: home)
    #expect(
      backAgain.status != 0, "a second run of the way-back block fails before it moves anything")

    let store = world.layout.storeFolder.path
    let names = try FileManager.default.contentsOfDirectory(atPath: store)
    #expect(
      !names.contains { $0.hasSuffix("-wal") || $0.hasSuffix("-shm") },
      "no log of the newer store stays beside the copy: \(names)")
    #expect(
      try await messageCount(in: "\(store)/commline.sqlite", home: home) == "1",
      "the store is the copy: the message before it is there, the one after it is not")
    let restored = try FileManager.default.attributesOfItem(
      atPath: "\(store)/commline.sqlite")[.posixPermissions]
    #expect(restored as? Int == 0o600, "the restored file is private")
  }
}
