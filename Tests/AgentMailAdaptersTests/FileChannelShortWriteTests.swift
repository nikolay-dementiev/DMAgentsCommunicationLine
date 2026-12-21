import AgentMailFileChannel
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

/// Gets half of the entry out and then fails, as a full disk does.
private struct HalfWriter: EntryWriter {
  func append(_ data: Data, to descriptor: Int32) throws {
    try SingleWriteEntryWriter().append(Data(data.prefix(data.count / 2)), to: descriptor)
    throw ChannelError.unavailable("mailbox write failed: errno 28")
  }
}

/// Another writer that ignores the lock gets its line in before the failure.
private struct InterleavedWriter: EntryWriter {
  func append(_ data: Data, to descriptor: Int32) throws {
    try SingleWriteEntryWriter().append(Data("\nsomeone else's line\n".utf8), to: descriptor)
    throw ChannelError.unavailable("mailbox write failed: errno 28")
  }
}

/// Another tool replaces the mailbox by rename after it was measured; the write then fails halfway
/// or goes through.
private struct ReplacingWriter: EntryWriter {
  let path: String
  let replacement: String
  let halfway: Bool

  func append(_ data: Data, to descriptor: Int32) throws {
    try FileManager.default.moveItem(atPath: path, toPath: path + ".old")
    try replacement.write(toFile: path, atomically: false, encoding: .utf8)
    let part = halfway ? Data(data.prefix(data.count / 2)) : data
    try SingleWriteEntryWriter().append(part, to: descriptor)
    if halfway { throw ChannelError.unavailable("mailbox write failed: errno 28") }
  }
}

@Suite struct FileChannelShortWriteTests {
  private let folder = TemporaryFolder()
  private let earlier = "## 2026-12-01 09:00 [BETA -> ALPHA: OLD] old\nbody\n"
  private let body = "first line\nsecond line\nthird line"

  @Test func aFailedAppendLeavesTheMailboxAsItWas() async throws {
    folder.write("box/MAILBOX.md", earlier)

    await #expect(throws: ChannelError.self) {
      _ = try await makeChannel(folder, writer: HalfWriter()).deliver(
        mail(idA, body: body), to: bob)
    }

    #expect(folder.read("box/MAILBOX.md") == earlier, "no half entry stays behind")
  }

  @Test func aFailedAppendNeverRemovesWhatAnotherWriterAdded() async throws {
    folder.write("box/MAILBOX.md", earlier)

    await #expect(throws: ChannelError.self) {
      _ = try await makeChannel(folder, writer: InterleavedWriter()).deliver(mail(idA), to: bob)
    }

    #expect(
      folder.read("box/MAILBOX.md") == earlier + "\nsomeone else's line\n",
      "only our own bytes may be taken back")
  }

  @Test func aHalfEntryNeverStaysWhenTheMailboxIsReplacedDuringTheWrite() async throws {
    folder.write("box/MAILBOX.md", earlier)
    let writer = ReplacingWriter(
      path: folder.file("box/MAILBOX.md"), replacement: "# new mailbox\n", halfway: true)

    await #expect(throws: ChannelError.self) {
      _ = try await makeChannel(folder, writer: writer).deliver(mail(idA, body: body), to: bob)
    }

    #expect(folder.read("box/MAILBOX.md") == "# new mailbox\n", "no half entry in the new file")
    #expect(folder.read("box/MAILBOX.md.old") == earlier, "and none in the old one")
  }

  @Test func anEntryWrittenToAReplacedMailboxIsNotReportedDelivered() async throws {
    folder.write("box/MAILBOX.md", earlier)
    let writer = ReplacingWriter(
      path: folder.file("box/MAILBOX.md"), replacement: "# new mailbox\n", halfway: false)

    let failure = await #expect(throws: ChannelError.self) {
      _ = try await makeChannel(folder, writer: writer).deliver(mail(idA, body: body), to: bob)
    }

    #expect("\(String(describing: failure))".contains("replaced"), "and says why")
    #expect(folder.read("box/MAILBOX.md") == "# new mailbox\n", "the reader's file has no entry")
  }

  @Test(arguments: ["first line\nsec", "first line\nsecond line\n"])
  func aCutEntryIsNotTakenForTheDeliveredOne(left: String) async throws {
    // What a process that died in the middle of its write leaves.
    folder.write(
      "box/MAILBOX.md",
      "## 2026-12-02 09:25 [ALPHA -> BETA: INFO] Subject\nMail-Id: \(idA) route=dual\n\n\(left)")

    let result = try await makeChannel(folder).deliver(mail(idA, body: body), to: bob)

    #expect(result == .delivered, "the whole message is written")
    #expect((folder.read("box/MAILBOX.md") ?? "").contains(body), "with its whole body")
  }
}
