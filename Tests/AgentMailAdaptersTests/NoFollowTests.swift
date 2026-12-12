import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

/// Every file the facade opens refuses a symbolic link in its last component, and the decoy the
/// link points at stays exactly as it was.
@Suite struct NoFollowTests {
  private let folder = TemporaryFolder()
  private let decoyText = "DECOY\n"

  private func decoy() -> String { folder.write("decoy", decoyText) }

  private func link(_ name: String) throws {
    try FileManager.default.createSymbolicLink(
      atPath: folder.file(name), withDestinationPath: decoy())
  }

  private func decoyIsUntouched() -> Bool { folder.read("decoy") == decoyText }

  @Test func aLinkedLedgerIsReportedAndNotWritten() throws {
    try link("ledger.jsonl")
    let ledger = JSONLLedger(path: folder.file("ledger.jsonl"), lockPath: folder.file("l.lock"))
    #expect(ledger.snapshot().unreadableReason != nil, "a linked ledger is reported as unreadable")
    #expect(throws: (any Error).self, "a linked ledger takes no append") {
      try ledger.markHandled(ItemKey(mailID: idA))
    }
    #expect(decoyIsUntouched(), "the decoy is untouched")
  }

  @Test func aLinkedEventLogIsComplainedAboutAndNotWritten() throws {
    try link("events.jsonl")
    let complaints = Collector()
    let log = JSONLEventLog(
      path: folder.file("events.jsonl"), op: "t", complain: { complaints.add($0) })
    log.record(Event(kind: "k", detail: "d"))
    #expect(!complaints.lines.isEmpty, "the refused write is reported")
    #expect(decoyIsUntouched(), "the decoy is untouched")
  }

  @Test func aLinkedChannelStateFileIsRefused() throws {
    try link("channels.json")
    let store = JSONChannelStateStore(path: folder.file("channels.json"))
    #expect(throws: (any Error).self, "reading through a link is refused") {
      _ = try store.health(of: .file)
    }
    #expect(throws: (any Error).self, "writing over a link is refused") {
      try store.set(nil, for: .file)
    }
    #expect(decoyIsUntouched(), "the decoy is untouched")
  }

  @Test func aLinkedWaiterLockIsRefused() throws {
    try link("waiter.lock")
    let lock = FlockWaiterLock(path: folder.file("waiter.lock"))
    #expect(throws: (any Error).self, "the waiter lock is not taken through a link") {
      _ = try lock.acquire()
    }
    #expect(throws: (any Error).self, "the held-probe does not follow a link either") {
      _ = try lock.isHeld()
    }
    #expect(decoyIsUntouched(), "the decoy is untouched")
  }

  @Test func aLinkedMailboxIsRefused() async throws {
    try FileManager.default.createDirectory(
      atPath: folder.file("box"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: folder.file("box/MAILBOX.md"), withDestinationPath: decoy())
    let channel = makeChannel(folder)
    await #expect(throws: (any Error).self, "reading a linked mailbox is refused") {
      _ = try await channel.pending()
    }
    await #expect(throws: (any Error).self, "delivering into a linked mailbox is refused") {
      _ = try await channel.deliver(mail(idA), to: bob)
    }
    #expect(decoyIsUntouched(), "the decoy is untouched")
  }

  @Test func aLinkedMailboxLockIsRefused() async throws {
    try FileManager.default.createDirectory(
      atPath: folder.file("box"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: folder.file("box/append.lock"), withDestinationPath: decoy())
    let channel = makeChannel(folder)
    await #expect(throws: (any Error).self, "the append lock is not opened through a link") {
      _ = try await channel.deliver(mail(idA), to: bob)
    }
    #expect(decoyIsUntouched(), "the decoy is untouched")
  }

  @Test func aLinkedCursorIsComplainedAboutAndShowsEverything() async throws {
    folder.write("box/MAILBOX.md", "")
    let complaints = Collector()
    let channel = makeChannel(folder, complain: { complaints.add($0) })
    _ = try await makeChannel(folder, role: "BETA").deliver(mail(idA), to: alice)
    let target = folder.write("cursor-decoy", "1\n")
    try FileManager.default.createSymbolicLink(
      atPath: folder.file("box/ALPHA.seen"), withDestinationPath: target)
    let pending = try await channel.pending()
    #expect(pending.count == 1, "a refused cursor shows every entry")
    #expect(!complaints.lines.isEmpty, "the refused cursor is reported")
  }
}

private final class Collector: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []
  func add(_ line: String) { lock.withLock { storage.append(line) } }
  var lines: [String] { lock.withLock { storage } }
}
