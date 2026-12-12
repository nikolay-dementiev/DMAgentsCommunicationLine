import AgentMailAdapters
import AgentMailDomain
import Testing

/// What the header grammar accepts is read back as written, and what would be read otherwise is
/// refused.
@Suite struct HeaderRoundTripTests {
  @Test(arguments: [
    "BETA:\u{301}X", "BETA]\u{301}X", "BETA[\u{301}X", "X-\u{301}>Y", "X->\u{301}Y", "a\u{2028}b",
    "a\n\u{301}b", "\u{301}BETA", "BETA\u{600}",
  ])
  func aValueThatWouldBeReadOtherwiseIsRefused(value: String) {
    #expect(!HeaderGrammar.isRole(value), "as a role")
    let onlyAnArrow = value.unicodeScalars.contains(">")
    #expect(HeaderGrammar.isTag(value) == onlyAnArrow, "as a tag, where an arrow is allowed")
  }

  @Test(arguments: [
    "BETA", "Build Lead", "build-bot", "a>b", "Вовк", "Équipe Ω", "e\u{301}quipe", " padded ",
    "👩‍💻", "-", "A - B",
  ])
  func anAcceptedRoleOrTagKeepsItsRecipient(value: String) throws {
    try #require(HeaderGrammar.isRole(value), "the grammar accepts it")
    for arrow in ["->", "→"] {
      let text = EntryFormatter.format(
        time: "2026-12-01 09:00", from: value, to: value, tag: value, subject: "s", arrow: arrow,
        mailID: "3f1c0000-0000-4000-8000-000000000001", route: "file", body: "b")
      let header = try #require(MailboxParser.parse(text).first?.header, "the header is read")

      #expect(
        [header.from, header.to, header.tag, header.subject].map { Array($0.utf8) }
          == [value, value, value, "s"].map { Array($0.utf8) }, "byte for byte with \(arrow)")
    }
  }
}
