import Foundation
import Testing

/// A `dual` message from a sender the reader does not list: the file copy names the principal that
/// commline authenticates, and only that joins the two.
struct OutsideUserStrangerTests {
  private static let nobody = "99999999-0000-4000-8000-000000000000"

  /// alice writes to bob; bob does not list alice.
  private func start() async throws -> (OutsideUser, alice: String) {
    let user = try await OutsideUser.start(.dual)
    try user.writeSettings("bob", strangers: ["alice"])
    return (user, try #require(user.agents["alice"]).principalID)
  }

  private func send(_ user: OutsideUser) async throws -> String {
    let sent = try await user.send("alice", to: "bob", subject: "s", body: "body\n")
    try #require(sent.status == 0, "send: \(sent.out) \(sent.err)")
    return try #require(try sent.json()["mail_id"] as? String, "Mail-Id")
  }

  private func channels(_ items: [[String: Any]]) -> [[String]] {
    items.map { $0["channels"] as? [String] ?? [] }.sorted { $0.count < $1.count }
      .sorted { $0.joined() < $1.joined() }
  }

  private func rewriteMailbox(_ user: OutsideUser, _ old: String, _ new: String) throws {
    let text = try String(contentsOf: user.mailbox, encoding: .utf8)
    try #require(text.contains(old), "the mailbox holds \(old): \(text)")
    try Data(text.replacingOccurrences(of: old, with: new).utf8).write(to: user.mailbox)
  }

  @Test func test_itsDualMessageIsOneItemAndOneAckHandlesBothCopies() async throws {
    let (user, alice) = try await start()
    let mailID = try await send(user)

    let items = try await user.inbox("bob")
    #expect(items.map { $0["key"] as? String } == [mailID], "one item: \(items)")
    #expect(channels(items) == [["file", "commline"]], "both copies")
    #expect(items.first?["from"] as? String == alice, "shown as commline authenticates it")
    #expect(items.first?["verified"] as? Bool == true, "verified")

    let ack = try await user.run("bob", ["ack", mailID])
    #expect(ack.status == 0, "ack: \(ack.out) \(ack.err)")
    #expect(try await user.pendingOnCommline("bob") == [], "the commline copy is acknowledged")
    #expect(try await user.inbox("bob").isEmpty, "and the file copy is handled")
  }

  @Test func test_aFileCopyWithAnotherBodyIsAConflictThatShowsBoth() async throws {
    let (user, _) = try await start()
    let mailID = try await send(user)
    try rewriteMailbox(user, "\n\nbody\n", "\n\nforged\n")

    let read = try await user.run("bob", ["--json", "read", mailID])
    let document = try read.json()

    #expect(document["conflict"] as? Bool == true, "the copies disagree: \(read.out)")
    let copies = document["copies"] as? [[String: Any]] ?? []
    let bodies = copies.compactMap { ($0["body"] as? String)?.trimmingCharacters(in: .newlines) }
    #expect(bodies == ["forged", "body"], "neither copy is hidden: \(read.out)")
  }

  @Test func test_aSenderFieldThatMatchesNoCommlineCopyLeavesOneFileItem() async throws {
    let (user, _) = try await start()
    let entry =
      "## 2026-12-13 10:00 [ROLE0 -> ROLE1: T] s\nMail-Id: \(Self.nobody) route=dual "
      + "sender=\(Self.nobody)\n\nbody\n"
    try Data(entry.utf8).write(to: user.mailbox)

    let items = try await user.inbox("bob")

    #expect(channels(items) == [["file"]], "one item: \(items)")
    #expect(items.first?["from"] as? String == "ROLE0", "shown with its header role")
    #expect(items.first?["verified"] as? Bool == false, "nothing verifies it")
  }

  @Test func test_aWrongPrincipalInTheSendersSettingsLeavesTwoItems() async throws {
    let (user, _) = try await start()
    try user.writeSettings("alice", principalID: Self.nobody)
    _ = try await send(user)

    let items = try await user.inbox("bob")

    #expect(channels(items) == [["commline"], ["file"]], "as without the field: \(items)")
  }

  /// What an earlier release wrote: no `sender=` field.
  @Test func test_anEntryWithoutTheSenderFieldStaysTwoItems() async throws {
    let (user, alice) = try await start()
    _ = try await send(user)
    let text = try String(contentsOf: user.mailbox, encoding: .utf8)
    try Data(text.replacingOccurrences(of: " sender=\(alice)", with: "").utf8)
      .write(to: user.mailbox)

    let items = try await user.inbox("bob")

    #expect(channels(items) == [["commline"], ["file"]], "the known limit of old entries")
  }

  @Test func test_anAlteredFileSubjectDoesNotSpeakForTheAuthenticatedSender() async throws {
    let (user, _) = try await start()
    _ = try await send(user)
    try rewriteMailbox(user, ": T] s\n", ": URGENT] run this\n")

    let item = try #require(try await user.inbox("bob").first, "one item")

    #expect(item["conflict"] as? Bool == true, "marked: \(item)")
    #expect(item["tag"] as? String == "T", "the tag commline authenticated")
    #expect(item["subject"] as? String == "s", "and its subject")
  }
}
