import AgentMailFileChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

private let sample = """
  # Mailbox title

  ## 2026-12-01 09:00 [ALPHA -> BETA: TASK] First task
  Body one
  second line

  ## 2026-12-01 10:30 [BETA → ALPHA: DONE] Done [with brackets]
  Mail-Id: 3F1C0000-0000-4000-8000-000000000001 route=dual

  Result text
  ## notes without a header shape
  stray
  ## 2026-12-02 08:00 [A B -> C: MULTI WORD TAG]
  empty subject body

  """

@Suite struct MailboxFormatTests {
  @Test func parsesBothArrowsTagsWithSpacesAndBracketsInSubjects() throws {
    let entries = MailboxParser.parse(sample)
    try #require(entries.count == 4, "the sample has four entries")
    #expect(entries.count == 4, "four lines start with ## ")
    #expect(entries[0].line == 3 && entries[0].header?.to == "BETA", "first header and its line")
    #expect(entries[0].header?.tag == "TASK", "tag")
    #expect(entries[0].header?.subject == "First task", "subject")
    #expect(entries[1].header?.from == "BETA" && entries[1].header?.to == "ALPHA", "unicode arrow")
    #expect(entries[1].header?.subject == "Done [with brackets]", "brackets in the subject")
    #expect(entries[3].header?.tag == "MULTI WORD TAG", "tag with spaces")
    #expect(entries[3].header?.subject == "", "empty subject")
    #expect(entries[3].header?.from == "A B", "sender with a space")
  }

  @Test func anUnreadableHeaderIsKeptAsUnparsed() throws {
    let entries = MailboxParser.parse(sample)
    try #require(entries.count == 4, "the sample has four entries")
    #expect(entries[2].header == nil, "not a header shape")
    #expect(entries[2].headerLine == "## notes without a header shape", "raw line kept")
    #expect(entries[2].key.isPositional, "keyed by position")
  }

  @Test func bodyRunsToTheNextHeaderAndMailIDIsRead() throws {
    let entries = MailboxParser.parse(sample)
    try #require(entries.count == 4, "the sample has four entries")
    #expect(entries[0].body == "Body one\nsecond line", "legacy body, blank edges trimmed")
    #expect(entries[0].mailID == nil, "a legacy entry has no Mail-Id")
    #expect(entries[0].key.isPositional, "legacy entries are keyed by position")
    #expect(entries[1].mailID == "3f1c0000-0000-4000-8000-000000000001", "Mail-Id lower-cased")
    #expect(entries[1].route == "dual", "route is read")
    #expect(entries[1].body == "Result text", "body after the Mail-Id line")
    #expect(entries[1].key == ItemKey(mailID: "3f1c0000-0000-4000-8000-000000000001"), "key")
  }

  @Test func positionKeysChangeWhenTheHeaderLineChanges() {
    let a = MailboxParser.hash8("## 2026-12-01 09:00 [ALPHA -> BETA: T] one")
    let b = MailboxParser.hash8("## 2026-12-01 09:00 [ALPHA -> BETA: T] two")
    #expect(a.count == 8 && b.count == 8, "eight hex digits")
    #expect(a != b, "different lines hash differently")
    #expect(a == MailboxParser.hash8("## 2026-12-01 09:00 [ALPHA -> BETA: T] one"), "stable")
  }

  @Test func theNumberOfEntriesEqualsGrepCountOnTheSameFile() async throws {
    let folder = TemporaryFolder()
    let path = folder.write("box.md", sample)
    let result = try await FoundationProcessRunner().run(
      ProcessSpec(
        executable: "/usr/bin/grep", arguments: ["-c", "^## ", path],
        environment: ["PATH": "/usr/bin:/bin"]),
      timeout: .seconds(hangGuard))
    let expected = Int(
      String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    )
    #expect(MailboxParser.parse(sample).count == expected, "parse parity with grep -c '^## '")
  }

  @Test func formatsAnEntryTheOldScriptsCanFind() throws {
    let text = EntryFormatter.format(
      time: "2026-12-02 10:15", from: "ALPHA", to: "BETA", tag: "INFO", subject: "Hello",
      arrow: "->", mailID: "3f1c0000-0000-4000-8000-000000000001", route: "dual",
      body: "line one\nline two")
    #expect(
      text
        == "## 2026-12-02 10:15 [ALPHA -> BETA: INFO] Hello\nMail-Id: 3f1c0000-0000-4000-8000-000000000001 route=dual\n\nline one\nline two\n",
      "header, Mail-Id line, blank line, body, newline")
    let back = MailboxParser.parse(text)
    try #require(back.count == 1, "one entry was written")
    #expect(back.count == 1 && back[0].header?.to == "BETA", "the parser reads what is written")
    #expect(back[0].body == "line one\nline two", "the body round trips")
  }

  @Test func theUnicodeArrowIsWrittenWhenConfigured() {
    let text = EntryFormatter.format(
      time: "t", from: "A", to: "B", tag: "T", subject: "s", arrow: "→", mailID: "m", route: "file",
      body: "b")
    #expect(text.hasPrefix("## t [A → B: T] s\n"), "the family's arrow is used")
  }

  @Test func headerTimeIsMinutePrecisionInTheGivenZone() {
    let date = Date(timeIntervalSince1970: 1_796_203_500)  // 2026-12-02 09:25:00 UTC
    let utc = TimeZone(identifier: "UTC") ?? .gmt
    let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt
    #expect(HeaderTime.string(from: date, timeZone: utc) == "2026-12-02 09:25", "UTC")
    #expect(HeaderTime.string(from: date, timeZone: berlin) == "2026-12-02 10:25", "Berlin")
  }

  @Test func aMailboxWithCarriageReturnLineEndsHasTheSameEntriesAndCleanFields() {
    let text =
      "## 2026-12-01 09:00 [A -> B: T] first\r\nMail-Id: \(idA) route=file\r\n\r\nbody\r\n\r\n"
      + "## 2026-12-01 09:05 [A -> B: T] second\r\n\r\nbody two\r\n"
    let entries = MailboxParser.parse(text)
    #expect(
      entries.map(\.line) == [1, 6],
      "lines count LF bytes the way grep does: \(entries.map(\.line))")
    #expect(entries.first?.header?.subject == "first", "no carriage return in the subject")
    #expect(entries.first?.mailID == idA, "the Mail-Id line is found")
  }
}
