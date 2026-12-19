import Foundation
import Testing

/// Mailbox files an outside user can end up with, read and written by the installed program.
struct OutsideUserMailboxTests {
  private static let waiting = "00000000-0000-4000-8000-000000000001"
  private static let entry =
    "## 2026-12-13 10:00 [ROLE0 -> ROLE1: T] waiting\nMail-Id: \(waiting) route=file\n\nbody\n"

  @Test(arguments: [OutsideUser.Way.file, .dual])
  func test_aMailboxThatIsNotUTF8_isRefusedAndLeftAsItIs(way: OutsideUser.Way) async throws {
    let user = try await OutsideUser.start(way)
    let bytes = Data(Self.entry.utf8) + Data([0xFF, 0xFE, 0x0A])
    try bytes.write(to: user.mailbox)

    try await expectRefused(user, saying: "not UTF-8")
    #expect(try Data(contentsOf: user.mailbox) == bytes, "no byte changed")
  }

  @Test(arguments: [OutsideUser.Way.file, .dual])
  func test_aMailboxThatIsALink_isRefusedAndItsTargetIsLeftAsItIs(way: OutsideUser.Way)
    async throws
  {
    let user = try await OutsideUser.start(way)
    let target = user.home.appendingPathComponent("elsewhere.md")
    try Data(Self.entry.utf8).write(to: target)
    try FileManager.default.removeItem(at: user.mailbox)
    try FileManager.default.createSymbolicLink(at: user.mailbox, withDestinationURL: target)

    try await expectRefused(user, saying: "symbolic link")
    #expect(try Data(contentsOf: target) == Data(Self.entry.utf8), "the target is not written")
  }

  /// A writer that died, or an editor, left the last entry without its end.
  @Test(arguments: [
    "## 2026-12-13 10:05 [ROLE0 -> RO",
    "## 2026-12-13 10:05 [ROLE0 -> ROLE1: T] cut\n\nthe first half of a sen",
  ])
  func test_anEntryAfterACutOne_losesNeither(cut: String) async throws {
    let user = try await OutsideUser.start(.file)
    try Data((Self.entry + "\n" + cut).utf8).write(to: user.mailbox)

    let sent = try await user.send("alice", to: "bob", subject: "after", body: "whole\n")
    #expect(sent.status == 0, "send: \(sent.out) \(sent.err)")
    let items = try await user.inbox("bob")
    let subjects = items.compactMap { $0["subject"] as? String }
    #expect(items.count == 3, "the entry before, the cut one and the new one: \(subjects)")
    #expect(subjects.contains("after"), "the new entry is its own")
    #expect(try String(contentsOf: user.mailbox, encoding: .utf8).contains(cut), "cut one kept")
  }

  /// Shown and warned about, with exit 0: the channel answered and nothing is missing, and a read
  /// can meet another writer in the middle of an entry.
  @Test func test_aCutLastEntry_isReported() async throws {
    let user = try await OutsideUser.start(.file)
    let cut = "## 2026-12-13 10:05 [ROLE0 -> ROLE1: T] cut\n\nthe first half of a sen"
    try Data(cut.utf8).write(to: user.mailbox)
    try Data("0\n".utf8).write(to: user.home.appendingPathComponent("box/ROLE1.seen"))

    let listed = try await user.run("bob", ["inbox"])
    #expect(listed.out.contains("cut"), "it is shown, not dropped: \(listed.out)")
    #expect(listed.status == 0, "the read is complete: \(listed.status) \(listed.err)")
    #expect(listed.err.contains("may be cut"), "and it says so: \(listed.err)")

    try Data((cut + "\n").utf8).write(to: user.mailbox)
    let whole = try await user.run("bob", ["inbox"])
    #expect(!whole.err.contains("may be cut"), "an ended line is not warned about: \(whole.err)")
  }

  /// Entries of one minute keep the order of the file: the cursor can only be moved in that order.
  @Test func test_entriesOfOneMinute_areListedInTheOrderOfTheFile() async throws {
    let user = try await OutsideUser.start(.file)
    let ids = ["ffffffff-0000-4000-8000-000000000000", "00000000-0000-4000-8000-000000000000"]
    let entries = ids.map {
      "## 2026-12-13 10:00 [ROLE0 -> ROLE1: T] s\nMail-Id: \($0) route=file\n\nbody\n"
    }
    try Data(entries.joined(separator: "\n").utf8).write(to: user.mailbox)

    let listed = try await user.inbox("bob").compactMap { $0["key"] as? String }
    #expect(listed.sorted() == ids.sorted(), "each is listed once: \(listed)")
    #expect(listed == ids, "the order of the file, not of the Mail-Id")
  }

  /// Another writer's clock is behind: the listed order is still one that `ack` can follow.
  @Test func test_headerTimesThatGoBackwards_doNotBreakTheOrderOfAcknowledgement() async throws {
    let user = try await OutsideUser.start(.file)
    let ids = (1...3).map { "0000000\($0)-0000-4000-8000-000000000000" }
    let entries = zip(ids, ["10:30", "10:10", "09:00"]).map { id, time in
      "## 2026-12-13 \(time) [ROLE0 -> ROLE1: T] s\nMail-Id: \(id) route=file\n\nbody\n"
    }
    try Data(entries.joined(separator: "\n").utf8).write(to: user.mailbox)

    let listed = try await user.inbox("bob").compactMap { $0["key"] as? String }
    #expect(listed == ids, "the order of the file")
    for key in listed {
      let ack = try await user.run("bob", ["ack", key])
      #expect(ack.status == 0, "ack \(key): \(ack.status) \(ack.out) \(ack.err)")
    }
  }

  /// Every operation that needs the mailbox fails or degrades, and names what is wrong.
  private func expectRefused(_ user: OutsideUser, saying reason: String) async throws {
    for arguments in [["status"], ["inbox"]] {
      let run = try await user.run("bob", arguments)
      #expect(run.status != 0, "\(arguments) exit: \(run.out)")
      #expect((run.out + run.err).contains(reason), "\(arguments) says why: \(run.out) \(run.err)")
    }
    let sent = try await user.send("alice", to: "bob", subject: "s", body: "body\n")
    if user.way.usesCommline {
      #expect(sent.status == 3, "partial: \(sent.out) \(sent.err)")
      #expect(try await user.pendingOnCommline("bob").count == 1, "the other copy arrived")
    } else {
      #expect(sent.status != 0 && sent.status != 3, "nothing delivered: \(sent.out)")
    }
    #expect((sent.out + sent.err).contains(reason), "send says why: \(sent.out) \(sent.err)")
    let ack = try await user.run("bob", ["ack", Self.waiting])
    #expect(ack.status != 0, "the item is in the refused mailbox: \(ack.out)")
    #expect(!ack.err.isEmpty, "and the failure is said")
    for state in ["state/bob/ledger.jsonl", "box/ROLE1.seen"] {
      let written = FileManager.default.fileExists(
        atPath: user.home.appendingPathComponent(state).path)
      #expect(!written, "nothing is recorded as handled: \(state)")
    }
  }
}

/// A folder given by a bare name lies under the current directory, which counts like any other.
struct OutsideUserRelativeFolderTests {
  @Test func test_aRelativeStateFolderUnderAFolderOthersCanWriteIsRefused() async throws {
    let user = try await OutsideUser.start(.file)
    let open = user.home.appendingPathComponent("open", isDirectory: true)
    try FileManager.default.createDirectory(
      at: open.appendingPathComponent("st"), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try FileManager.default.setAttributes([.posixPermissions: 0o707], ofItemAtPath: open.path)

    let listed = try await user.finish(
      try user.spawn("alice", ["--state-dir", "st", "inbox"], directory: open))

    #expect(listed.status != 0, "refused: \(listed.out) \(listed.err)")
    #expect(listed.err.contains("others can write"), "and why: \(listed.err)")
  }

  @Test func test_aMissingStateFolderUnderAFolderOthersCanWriteIsNotMade() async throws {
    let user = try await OutsideUser.start(.file)
    let open = user.home.appendingPathComponent("open", isDirectory: true)
    try FileManager.default.createDirectory(at: open, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o707], ofItemAtPath: open.path)
    let state = open.appendingPathComponent("st").path

    let listed = try await user.run("alice", ["--state-dir", state, "inbox"])

    #expect(listed.status != 0, "refused: \(listed.out) \(listed.err)")
    #expect(!FileManager.default.fileExists(atPath: state), "and nothing was made there")
  }
}
