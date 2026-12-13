import Foundation
import Testing

/// Each way to use the mail programs, from an installed tree: send, wait, inbox, read, ack.
struct OutsideUserThreeWaysTests {
  @Test(arguments: [OutsideUser.Way.file, .commline, .dual])
  func test_aMessageGoesFromOneAgentToAnother(way: OutsideUser.Way) async throws {
    let user = try await OutsideUser.start(way)
    if !way.usesCommline { #expect(try filesNamedCommline(under: user.home) == [], "no commline") }

    let waiter = try user.spawn("bob", ["wait", "--poll-seconds", "0.3"])
    defer { if waiter.isRunning { waiter.terminate() } }
    try await OutsideUser.wait(for: "the waiter taking its lock") {
      try await user.run("bob", ["status"]).out.contains("waiter running")
    }
    let body = "first line\n\nthird line"
    let sent = try await user.send("alice", to: "bob", subject: "Hello", body: body + "\n")
    #expect(sent.status == 0, "send: \(sent.err)")
    let mailID = try #require(try sent.json()["mail_id"] as? String, "a Mail-Id: \(sent.out)")

    // What each channel holds, before anything reads it.
    if way.usesFile {
      #expect(try user.entries(of: mailID) == 1, "one entry in the mailbox file")
    } else {
      #expect(!FileManager.default.fileExists(atPath: user.mailbox.path), "no mailbox file")
    }
    if way.usesCommline {
      #expect(try await user.pendingOnCommline("bob").count == 1, "one message on commline")
    }
    #expect(try await user.finish(waiter).status == 0, "the waiter woke: \(waiter.standardError)")

    let items = try await user.inbox("bob")
    let channels = (way.usesFile ? ["file"] : []) + (way.usesCommline ? ["commline"] : [])
    #expect(items.count == 1, "one item: \(items)")
    #expect(items.first?["key"] as? String == mailID, "keyed by the Mail-Id")
    #expect(items.first?["channels"] as? [String] == channels, "from each channel of the way")
    #expect(items.first?["from"] as? String == "alice", "the sender is named")

    let read = try await user.run("bob", ["--json", "read", mailID])
    let copies = try #require(try read.json()["copies"] as? [[String: Any]], "copies: \(read.err)")
    #expect(
      copies.compactMap { $0["body"] as? String }
        .map { $0.trimmingCharacters(in: .newlines) } == channels.map { _ in body },
      "the exact body on each channel")

    let ack = try await user.run("bob", ["ack", mailID])
    #expect(ack.status == 0, "ack: \(ack.err)")
    // Before any inbox, which would finish an acknowledgement that the ack had left out.
    if way.usesCommline {
      #expect(try await user.pendingOnCommline("bob") == [], "commline is acknowledged")
    }
    #expect(try await user.inbox("bob").isEmpty, "nothing is left")
    if way.usesFile {
      let cursor = user.home.appendingPathComponent("box/ROLE1.seen")
      #expect(FileManager.default.fileExists(atPath: cursor.path), "the file cursor moved")
    }
  }

  private func filesNamedCommline(under home: URL) throws -> [String] {
    try FileManager.default.subpathsOfDirectory(atPath: home.path)
      .filter { ($0 as NSString).lastPathComponent.hasPrefix("commline") }
      .filter { !$0.hasSuffix("commline-mail-manifest.json") }
  }
}
