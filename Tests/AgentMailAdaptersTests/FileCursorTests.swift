import AgentMailFileChannel
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

private let ids = (1...6).map { "0000000\($0)-0000-4000-8000-000000000000" }

/// Builds a mailbox of entries `(addressee, mailID or nil)` and returns the header line numbers.
private func mailbox(_ entries: [(String, String?)], to folder: TemporaryFolder) -> [Int] {
  var text = ""
  var lines: [Int] = []
  var line = 1
  for (index, entry) in entries.enumerated() {
    lines.append(line)
    text += "## 2026-12-01 09:0\(index) [BETA -> \(entry.0): T\(index)] subject \(index)\n"
    line += 1
    if let id = entry.1 {
      text += "Mail-Id: \(id) route=file\n"
      line += 1
    }
    text += "body \(index)\n\n"
    line += 2
  }
  folder.write("box/MAILBOX.md", text)
  return lines
}

private func handled(_ keys: ItemKey...) -> LedgerSnapshot {
  keys.reduce(LedgerSnapshot.empty) { $0.adding($1) }
}

/// Every entry of these mailboxes comes from BETA, which the address book names bob.
private func key(_ id: String) -> ItemKey { ItemKey(mailID: id, sender: "bob") }

@Suite struct FileCursorTests {
  private let folder = TemporaryFolder()

  private func cursor() -> String? { folder.read("box/ALPHA.seen") }

  @Test func pendingListsOnlyEntriesToMyRoleAfterTheCursorAndUnparsedHeaders() async throws {
    let lines = mailbox(
      [("ALPHA", ids[0]), ("OTHER", ids[1]), ("ALPHA", ids[2]), ("ALPHA", nil)], to: folder)
    folder.write("box/ALPHA.seen", "\(lines[0])\n")
    var text = folder.read("box/MAILBOX.md") ?? ""
    text += "## stray note\nhello\n"
    folder.write("box/MAILBOX.md", text)
    let copies = try await makeChannel(folder).pending()
    try #require(copies.count == 3, "the entry to OTHER and the one before the cursor are not mine")
    #expect(
      copies.map(\.key) == [key(ids[2]), copies[1].key, copies[2].key],
      "after the cursor, mine and unparsed")
    #expect(copies.count == 3, "the entry to OTHER and the one before the cursor are not mine")
    #expect(copies[0].from == "bob" && copies[0].fromResolved, "BETA resolves to the peer bob")
    #expect(copies[0].tag == "T2" && copies[0].subject == "subject 2", "tag and subject")
    #expect(copies[0].channel == .file && copies[0].body == nil, "header only")
    #expect(copies[1].key.isPositional && copies[1].parsed, "a legacy entry is keyed by position")
    #expect(!copies[2].parsed && copies[2].key.isPositional, "the stray header is unparsed")
    #expect(copies[0].receivedMs == 1_796_115_720_000, "minute time in the configured zone, as ms")
  }

  @Test func ackMovesTheCursorToTheLastAddressedHeaderOfTheHandledRun() async throws {
    let lines = mailbox([("ALPHA", ids[0]), ("OTHER", ids[1]), ("ALPHA", ids[2])], to: folder)
    let acked = try await makeChannel(folder).acknowledge(
      handled: handled(key(ids[0]), key(ids[2])))
    #expect(acked == [key(ids[0]), key(ids[2])], "both copies acknowledged")
    #expect(cursor() == "\(lines[2])\n", "the cursor is a bare line number plus a newline")
  }

  @Test func theCursorNeverPassesAnUnhandledEntry() async throws {
    let lines = mailbox([("ALPHA", ids[0]), ("ALPHA", ids[1]), ("ALPHA", ids[2])], to: folder)
    await #expect(throws: ChannelError.self, "the later handled entry is reported as not acked") {
      _ = try await makeChannel(folder).acknowledge(handled: handled(key(ids[0]), key(ids[2])))
    }
    #expect(
      cursor() == "\(lines[0])\n", "stops before the unhandled middle entry, not at the newest")
  }

  @Test func anEntryAppendedAfterInboxIsNotPassedByAnAck() async throws {
    let lines = mailbox([("ALPHA", ids[0]), ("ALPHA", ids[1])], to: folder)
    let channel = makeChannel(folder)
    let seen = try await channel.pending()
    #expect(seen.count == 2, "inbox saw two entries")
    _ = try await makeChannel(folder, role: "BETA").deliver(
      OutgoingMail(mailID: ids[3], tag: "T", subject: "late", body: "b", route: .file), to: alice)
    _ = try await channel.acknowledge(handled: handled(key(ids[0]), key(ids[1])))
    #expect(cursor() == "\(lines[1])\n", "the late entry (newest header) is not marked read")
    let after = try await channel.pending()
    #expect(after.map(\.key) == [key(ids[3])], "it is still waiting")
  }

  @Test func theCursorNeverMovesBackwards() async throws {
    let lines = mailbox([("ALPHA", ids[0]), ("ALPHA", ids[1])], to: folder)
    folder.write("box/ALPHA.seen", "\(lines[1])\n")
    let acked = try await makeChannel(folder).acknowledge(handled: handled(key(ids[0])))
    #expect(acked.isEmpty, "everything before the cursor is already read")
    #expect(cursor() == "\(lines[1])\n", "a higher cursor is left alone")
  }

  @Test func anUnparsedHeaderBlocksTheCursorUntilItIsHandled() async throws {
    var lines = mailbox([("ALPHA", ids[0])], to: folder)
    var text = folder.read("box/MAILBOX.md") ?? ""
    let strayLine = text.split(separator: "\n", omittingEmptySubsequences: false).count
    text +=
      "## stray note\nhello\n\n## 2026-12-01 09:05 [BETA -> ALPHA: T9] last\nMail-Id: \(ids[4]) route=file\nz\n"
    folder.write("box/MAILBOX.md", text)
    let all = MailboxParser.parse(text)
    lines.append(all[2].line)
    let channel = makeChannel(folder)
    _ = try? await channel.acknowledge(handled: handled(key(ids[0]), key(ids[4])))
    #expect(
      cursor() == "\(lines[0])\n", "blocked by the unhandled stray header at line \(strayLine)")
    _ = try await channel.acknowledge(handled: handled(key(ids[0]), key(ids[4]), all[1].key))
    #expect(cursor() == "\(lines[1])\n", "once the stray header is handled the cursor passes it")
  }

  @Test func aNonNumericCursorFileReadsAsZero() async throws {
    _ = mailbox([("ALPHA", ids[0])], to: folder)
    folder.write("box/ALPHA.seen", "garbage\n")
    let copies = try await makeChannel(folder).pending()
    #expect(copies.count == 1, "everything is after cursor 0, as the old waiter reads it")
  }

  @Test func readCopyReturnsTheBodyAndRefusesAMovedEntry() async throws {
    _ = mailbox([("ALPHA", ids[0]), ("ALPHA", nil)], to: folder)
    let channel = makeChannel(folder)
    let copies = try await channel.pending()
    try #require(copies.count == 2, "two entries are pending")
    #expect(try await channel.readCopy(copies[0]).body == "body 0", "body of the Mail-Id entry")
    #expect(try await channel.readCopy(copies[1]).body == "body 1", "body of the legacy entry")
    folder.write("box/MAILBOX.md", "\n\n" + (folder.read("box/MAILBOX.md") ?? ""))
    await #expect(throws: ChannelError.self, "the entry is no longer at that line") {
      _ = try await channel.readCopy(copies[1])
    }
  }

  @Test func probeFailsForAnUnreadableMailbox() async throws {
    folder.write("box/MAILBOX.md", "## x\n", mode: 0o000)
    await #expect(throws: (any Error).self, "an unreadable mailbox is a channel fault") {
      try await makeChannel(folder).probe()
    }
  }

  @Test func aPollingCallerIsToldOnceThatTheLastEntryMayBeCut() async throws {
    folder.write("box/MAILBOX.md", "## 2026-10-17 09:00 [BETA -> ALPHA: T] s\n\nbody")
    let complaints = Complaints()
    let channel = makeChannel(folder, complain: { complaints.add($0) })

    _ = try await channel.pending()
    _ = try await channel.pending()

    #expect(
      complaints.all.filter { $0.contains("may be cut") }.count == 1,
      "one warning for one entry: \(complaints.all)")
  }

  @Test func aCursorThatIsNotANumberShowsEveryEntryAndIsReported() async throws {
    _ = mailbox([("ALPHA", ids[0]), ("ALPHA", ids[1])], to: folder)
    folder.write("box/ALPHA.seen", "12abc\n")
    let complaints = Complaints()
    let copies = try await makeChannel(folder, complain: { complaints.add($0) }).pending()
    #expect(copies.count == 2, "mail is shown rather than hidden")
    #expect(complaints.all.count == 1, "and the damage is reported once: \(complaints.all)")
  }

  @Test func aCursorBeyondTheEndOfTheMailboxShowsEveryEntryAndIsReported() async throws {
    _ = mailbox([("ALPHA", ids[0])], to: folder)
    folder.write("box/ALPHA.seen", "9999\n")
    let complaints = Complaints()
    let copies = try await makeChannel(folder, complain: { complaints.add($0) }).pending()
    #expect(copies.count == 1, "an archived mailbox does not hide new entries")
    #expect(complaints.all.count == 1, "the stale cursor is reported: \(complaints.all)")
  }

  @Test func acknowledgingALaterEntryWhileAnEarlierOneIsPendingIsReportedNotOk() async throws {
    _ = mailbox([("ALPHA", ids[0]), ("ALPHA", ids[1])], to: folder)
    await #expect(throws: ChannelError.self, "the cursor cannot move past the unhandled entry") {
      _ = try await makeChannel(folder).acknowledge(handled: handled(key(ids[1])))
    }
    #expect(cursor() == nil, "the cursor did not move")
  }
}

private final class Complaints: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []
  var all: [String] { lock.withLock { lines } }
  func add(_ line: String) { lock.withLock { lines.append(line) } }
}
