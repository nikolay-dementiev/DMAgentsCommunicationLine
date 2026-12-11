import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

private let entry =
  "## 2026-12-01 09:00 [BETA -> ALPHA: T] subject\nMail-Id: \(idA) route=file\n\nbody\n"

/// A mailbox that does not exist is a fault of the channel: reading it as empty, or creating it,
/// hides mail behind a typo in a path.
@Suite struct FileChannelMissingMailboxTests {
  private let folder = TemporaryFolder()

  private func isUnavailable(_ operation: () async throws -> Void) async -> Bool {
    do {
      try await operation()
      return false
    } catch ChannelError.unavailable {
      return true
    } catch {
      return false
    }
  }

  @Test func probeNamesAMailboxThatDoesNotExist() async throws {
    folder.write("box/other.txt", "x")
    let channel = makeChannel(folder)
    #expect(await isUnavailable { try await channel.probe() }, "probe fails, it does not pass")
  }

  @Test func pendingNamesAMailboxThatDoesNotExist() async throws {
    folder.write("box/other.txt", "x")
    let channel = makeChannel(folder)
    #expect(await isUnavailable { _ = try await channel.pending() }, "no empty inbox")
  }

  @Test func theMessageNamesThePath() async throws {
    folder.write("box/other.txt", "x")
    do {
      try await makeChannel(folder).probe()
      Issue.record("probe passed for a mailbox that does not exist")
    } catch let ChannelError.unavailable(message) {
      #expect(message.contains(folder.file("box/MAILBOX.md")), "the path is named: \(message)")
    }
  }

  @Test func acknowledgeAndReadCopyFailForAMissingMailbox() async throws {
    folder.write("box/other.txt", "x")
    let channel = makeChannel(folder)
    let copy = ChannelCopy(
      channel: .file, key: ItemKey(mailID: idA), reference: "1", from: "bob", fromResolved: true,
      tag: "T", subject: "s", receivedMs: 0, body: nil, parsed: true)
    #expect(
      await isUnavailable {
        _ = try await channel.acknowledge(handled: LedgerSnapshot(handled: []))
      },
      "ack fails")
    #expect(await isUnavailable { _ = try await channel.readCopy(copy) }, "read fails")
  }

  @Test func acknowledgeCreatesNoFolderAndNoLockForAMissingMailbox() async throws {
    let handled = LedgerSnapshot(handled: [])
    await #expect(throws: (any Error).self, "ack fails") {
      _ = try await makeChannel(folder).acknowledge(handled: handled)
    }
    #expect(
      !FileManager.default.fileExists(atPath: folder.file("box")),
      "neither the folder nor the lock was created")
  }

  @Test func deliverCreatesNeitherTheFileNorItsFolders() async throws {
    let result = await isUnavailable {
      _ = try await makeChannel(folder).deliver(mail(idA), to: bob)
    }
    #expect(result, "the send fails")
    #expect(folder.read("box/MAILBOX.md") == nil, "no mailbox was created")
    #expect(
      !FileManager.default.fileExists(atPath: folder.file("box")), "no folder was created either")
  }

  @Test func deliverIntoAnExistingFolderStillCreatesNoMailbox() async throws {
    folder.write("box/other.txt", "x")
    let result = await isUnavailable {
      _ = try await makeChannel(folder).deliver(mail(idA), to: bob)
    }
    #expect(result, "the send fails")
    #expect(folder.read("box/MAILBOX.md") == nil, "no mailbox was created")
  }
}

@Suite struct FileChannelMissingCursorTests {
  private let folder = TemporaryFolder()

  @Test func aMissingCursorShowsEveryEntryAndIsSaid() async throws {
    folder.write("box/MAILBOX.md", entry)
    let complaints = Complaints()
    let copies = try await makeChannel(folder, complain: { complaints.add($0) }).pending()
    #expect(copies.count == 1, "every entry is shown")
    #expect(complaints.all.count == 1, "and the missing cursor is reported: \(complaints.all)")
    #expect(
      complaints.all.first?.contains(folder.file("box/ALPHA.seen")) == true, "naming the path")
  }

  @Test func theMissingCursorIsSaidOncePerChannelNotOnEveryCall() async throws {
    folder.write("box/MAILBOX.md", entry)
    let complaints = Complaints()
    let channel = makeChannel(folder, complain: { complaints.add($0) })
    _ = try await channel.pending()
    _ = try await channel.pending()
    #expect(complaints.all.count == 1, "one complaint for repeated polls: \(complaints.all)")
  }

  @Test func theFirstAcknowledgementStillWritesTheCursor() async throws {
    folder.write("box/MAILBOX.md", entry)
    let handled = LedgerSnapshot(handled: [ItemKey(mailID: idA).ledgerValue])
    _ = try await makeChannel(folder).acknowledge(handled: handled)
    #expect(folder.read("box/ALPHA.seen") == "1\n", "the cursor file is created by an ack")
  }
}

/// A file that ends in CRLF has the same number of lines as `grep -c ''` counts, so a cursor one
/// past the last line is a stale cursor in both.
@Suite struct FileChannelLineCountTests {
  private let folder = TemporaryFolder()

  @Test func aCursorOnePastTheLastLineOfACRLFMailboxIsReported() async throws {
    let text = entry.replacingOccurrences(of: "\n", with: "\r\n")
    folder.write("box/MAILBOX.md", text)
    let grepCount = text.utf8.filter { $0 == 0x0A }.count
    folder.write("box/ALPHA.seen", "\(grepCount + 1)\n")
    let complaints = Complaints()
    let copies = try await makeChannel(folder, complain: { complaints.add($0) }).pending()
    #expect(copies.count == 1, "mail is shown rather than hidden")
    #expect(complaints.all.count == 1, "the cursor past the end is reported: \(complaints.all)")
  }

  @Test func theLastLineOfACRLFMailboxIsAValidCursor() async throws {
    let text = entry.replacingOccurrences(of: "\n", with: "\r\n")
    folder.write("box/MAILBOX.md", text)
    let grepCount = text.utf8.filter { $0 == 0x0A }.count
    folder.write("box/ALPHA.seen", "\(grepCount)\n")
    let complaints = Complaints()
    let copies = try await makeChannel(folder, complain: { complaints.add($0) }).pending()
    #expect(copies.isEmpty, "everything is read")
    #expect(complaints.all.isEmpty, "and nothing is reported: \(complaints.all)")
  }

  @Test func aMailboxHoldingOnlyACarriageReturnStillReadsTheNextEntry() async throws {
    folder.write("box/MAILBOX.md", "\r")
    _ = try await makeChannel(folder).deliver(mail(idA), to: bob)
    let copies = try await makeChannel(folder, role: "BETA").pending()
    #expect(copies.count == 1, "the entry that was written can be read back")
  }

  @Test func aCRLFMailboxIsSeparatedLikeAnLFOne() async throws {
    folder.write("box/MAILBOX.md", "## 2026-12-01 09:00 [BETA -> ALPHA: T] s\r\nbody\r\n")
    _ = try await makeChannel(folder).deliver(mail(idA), to: bob)
    let written = folder.read("box/MAILBOX.md") ?? ""
    #expect(
      written.hasPrefix("## 2026-12-01 09:00 [BETA -> ALPHA: T] s\r\nbody\r\n\n## 2026"),
      "one blank line before the new entry: \(written.debugDescription)")
  }
}

private final class Complaints: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []
  var all: [String] { lock.withLock { lines } }
  func add(_ line: String) { lock.withLock { lines.append(line) } }
}
