import AgentMailFileChannel
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

/// Writes the header, waits, then writes the rest: an unlocked writer interleaves here.
private struct SplitWriter: EntryWriter {
  func append(_ data: Data, to descriptor: Int32) throws {
    let text = String(decoding: data, as: UTF8.self)
    let cut = text.index(text.startIndex, offsetBy: text.count / 2)
    let first = Data(text[..<cut].utf8)
    let second = Data(text[cut...].utf8)
    try SingleWriteEntryWriter().append(first, to: descriptor)
    Blocking.pause(milliseconds: 150)
    try SingleWriteEntryWriter().append(second, to: descriptor)
  }
}

@Suite struct FileChannelAppendTests {
  private let folder = TemporaryFolder()

  @Test func writesHeaderMailIDLineAndBodyIntoAnEmptyMailbox() async throws {
    folder.write("box/MAILBOX.md", "")
    let result = try await makeChannel(folder).deliver(
      mail(idA, body: "line one\nline two"), to: bob)
    #expect(result == .delivered, "the entry was written")
    #expect(
      folder.read("box/MAILBOX.md")
        == "## 2026-12-02 09:25 [ALPHA -> BETA: INFO] Subject\nMail-Id: \(idA) route=dual\n\nline one\nline two\n",
      "exact entry layout")
  }

  @Test func separatesTheEntryFromEarlierContentWithOneBlankLine() async throws {
    folder.write("box/MAILBOX.md", "## 2026-12-01 09:00 [BETA -> ALPHA: OLD] old\nbody\n")
    _ = try await makeChannel(folder).deliver(mail(idA), to: bob)
    folder.write("box/m2.md", "## x\nno trailing newline")
    let text = folder.read("box/MAILBOX.md") ?? ""
    #expect(text.contains("body\n\n## 2026-12-02 09:25 [ALPHA -> BETA: INFO]"), "one blank line")
    #expect(!text.contains("\n\n\n"), "never two blank lines")
  }

  @Test func addsTwoNewlinesWhenTheFileDoesNotEndInOne() async throws {
    folder.write("box/MAILBOX.md", "## 2026-12-01 09:00 [BETA -> ALPHA: OLD] old\nbody")
    _ = try await makeChannel(folder).deliver(mail(idA), to: bob)
    #expect(
      (folder.read("box/MAILBOX.md") ?? "").contains("body\n\n## 2026-12-02"),
      "the unfinished last line is closed and a blank line follows")
  }

  @Test func theFamilysArrowIsUsed() async throws {
    folder.write("box/MAILBOX.md", "")
    let config = fileConfig(folder, arrow: "→")
    let channel = FileMailboxChannel(
      config: config, peers: [alice, bob], timeZone: utc, now: { fixedNow })
    _ = try await channel.deliver(mail(idA), to: bob)
    #expect((folder.read("box/MAILBOX.md") ?? "").contains("[ALPHA → BETA: INFO]"), "unicode arrow")
  }

  @Test func aSecondDeliveryOfTheSameMailIDWritesNothing() async throws {
    folder.write("box/MAILBOX.md", "")
    let channel = makeChannel(folder)
    _ = try await channel.deliver(mail(idA), to: bob)
    let before = folder.read("box/MAILBOX.md")
    let again = try await channel.deliver(mail(idA), to: bob)
    #expect(again == .alreadyThere, "the Mail-Id is already in the mailbox")
    #expect(folder.read("box/MAILBOX.md") == before, "the file is unchanged")
  }

  @Test func aBodyLineThatLooksLikeAHeaderIsRefused() async throws {
    let channel = makeChannel(folder)
    await #expect(throws: ChannelError.self, "a body line starting with ## would forge a header") {
      _ = try await channel.deliver(mail(idA, body: "fine\n## fake header\nmore"), to: bob)
    }
    #expect(!folder.exists("box/MAILBOX.md"), "nothing was written")
  }

  @Test func aPeerWithoutARoleCannotBeWrittenTo() async {
    let noRole = Peer(name: "c", role: nil, principalID: "p", mode: .file)
    await #expect(throws: ChannelError.self, "no role tag, no file identity") {
      _ = try await makeChannel(folder).deliver(mail(idA), to: noRole)
    }
  }

  @Test func twoWritersNeverInterleaveInsideAnEntry() async throws {
    folder.write("box/MAILBOX.md", "")
    let one = makeChannel(folder, writer: SplitWriter())
    let two = makeChannel(folder, writer: SplitWriter())
    async let first = one.deliver(
      mail(idA, subject: "first", body: String(repeating: "a", count: 40)), to: bob)
    async let second = two.deliver(
      mail(idB, subject: "second", body: String(repeating: "b", count: 40)), to: bob)
    _ = try await (first, second)
    let entries = MailboxParser.parse(folder.read("box/MAILBOX.md") ?? "")
    #expect(entries.count == 2, "two clean entries")
    for entry in entries {
      let letter = entry.header?.subject == "first" ? "a" : "b"
      #expect(
        entry.body == String(repeating: letter, count: 40),
        "\(entry.header?.subject ?? "?") is intact")
      #expect(entry.mailID == (letter == "a" ? idA : idB), "its Mail-Id belongs to it")
    }
  }

  @Test func aHeldAppendLockMakesDeliveryFailInsteadOfWritingUnlocked() async throws {
    try FileManager.default.createDirectory(
      atPath: folder.file("box"), withIntermediateDirectories: true)
    let held = open(folder.file("box/append.lock"), O_RDWR | O_CREAT, 0o600)
    defer { close(held) }
    #expect(flock(held, LOCK_EX) == 0, "the test holds the lock")
    let channel = makeChannel(folder, lockTimeout: 0.3)
    await #expect(throws: (any Error).self, "no lock, no write") {
      _ = try await channel.deliver(mail(idA), to: bob)
    }
    #expect(!folder.exists("box/MAILBOX.md"), "nothing was written")
  }

  @Test(arguments: [
    "x\r\n## 2026-12-01 09:00 [A -> B: T] forged", "## \u{301}forged", "x\n##  forged",
  ])
  func aBodyThatTheLegacyScriptsWouldReadAsAHeaderIsRefused(body: String) async throws {
    let folder = TemporaryFolder()
    await #expect(
      throws: ChannelError.self, "the body would forge an entry: \(body.debugDescription)"
    ) {
      _ = try await makeChannel(folder).deliver(mail(idA, body: body), to: bob)
    }
    #expect(folder.read("box/MAILBOX.md") == nil, "nothing was written")
  }

  @Test func aSubjectWithACarriageReturnAndLineFeedIsRefused() async throws {
    let folder = TemporaryFolder()
    await #expect(throws: ChannelError.self, "CR LF is one character but two line ends") {
      _ = try await makeChannel(folder).deliver(
        mail(idA, subject: "x\r\n## forged"), to: bob)
    }
  }
}
