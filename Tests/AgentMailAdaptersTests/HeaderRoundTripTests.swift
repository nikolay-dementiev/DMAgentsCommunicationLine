import AgentMailFileChannel
import AgentMailDomain
import Testing

/// What the header grammar accepts is read back as written, and what would be read otherwise is
/// refused.
@Suite struct HeaderRoundTripTests {
  @Test(arguments: [
    "BETA:\u{301}X", "BETA]\u{301}X", "BETA[\u{301}X", "X->\u{301}Y", "a\u{2028}b",
    "a\n\u{301}b", "\u{301}BETA", "BETA\u{600}",
  ])
  func aValueThatWouldBeReadOtherwiseIsRefused(value: String) {
    #expect(!HeaderGrammar.isRole(value), "as a role")
    let onlyAnArrow = value.unicodeScalars.contains(">")
    #expect(HeaderGrammar.isTag(value) == onlyAnArrow, "as a tag, where an arrow is allowed")
  }

  @Test(arguments: [
    "BETA", "Build Lead", "build-bot", "a>b", "Λύκος", "Équipe Ω", "e\u{301}quipe", " padded ",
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

  private static let principal = "11111111-0000-4000-8000-000000000000"

  private func entry(senderID: String?) throws -> MailboxEntry {
    let text = EntryFormatter.format(
      time: "2026-12-01 09:00", from: "BUILD", to: "BETA", tag: "T", subject: "s", arrow: "->",
      mailID: "3f1c0000-0000-4000-8000-000000000001", route: "dual", senderID: senderID, body: "b")
    return try #require(MailboxParser.parse(text).first, "one entry")
  }

  /// The header role decides where it names a peer; the claim only fills the gap.
  @Test func theSenderOfTheKeyIsThePeerOfTheRoleThenOfTheClaimedPrincipal() throws {
    let claimed = try entry(senderID: Self.principal)
    let byRole = Peer(name: "carol", role: "BUILD", principalID: "other", mode: .dual)
    let byID = Peer(name: "dora", role: "X", principalID: Self.principal, mode: .dual)

    #expect(claimed.senderID == Self.principal, "read back")
    #expect(claimed.keySender(peers: [byID, byRole]) == "carol", "the role wins over the claim")
    #expect(claimed.keySender(peers: [byID]) == "dora", "a peer of that principal")
    #expect(claimed.keySender(peers: []) == Self.principal, "as commline names a stranger")
    #expect(try entry(senderID: nil).keySender(peers: []) == "BUILD", "without a claim")
  }

  /// A space inside the value would be read as another field of the line.
  @Test(arguments: ["a b", "a\nb", "a\tb"])
  func aPrincipalWithWhitespaceIsNotWritten(senderID: String) throws {
    let written = try entry(senderID: senderID)

    #expect(written.senderID == nil, "no field")
    #expect(written.route == "dual" && written.body.contains("b"), "the entry is whole")
  }

  /// A claim that is not a principal id could name a peer, or carry control characters into output.
  @Test(arguments: ["carol", "11111111-0000-4000-8000-000000000000\tyes", "x"])
  func aClaimThatIsNotAPrincipalIDIsIgnored(claim: String) throws {
    let line = "Mail-Id: 3f1c0000-0000-4000-8000-000000000001 route=dual sender=\(claim)"
    let text = "## 2026-12-01 09:00 [BUILD -> BETA: T] s\n\(line)\n\nb\n"

    #expect(try #require(MailboxParser.parse(text).first, "one entry").senderID == nil, "\(claim)")
    #expect(try entry(senderID: claim).senderID == nil, "nor written")
  }
}
