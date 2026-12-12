import AgentMailDomain
import Testing

private func copy(
  _ channel: ChannelID, id: String, subject: String = "s", body: String? = "b",
  from: String = "peer", resolved: Bool = true, tag: String = "T", at: Int = 1
) -> ChannelCopy {
  ChannelCopy(
    channel: channel, key: ItemKey(mailID: id), reference: "r-\(id)", from: from,
    fromResolved: resolved, tag: tag, subject: subject, receivedMs: at, body: body, parsed: true)
}

@Suite struct ItemMergerTests {
  private let a = "11111111-1111-1111-1111-111111111111"
  private let b = "22222222-2222-2222-2222-222222222222"

  @Test func sameSubjectAndBodyWithDifferentMailIDsStayTwoItems() {
    let items = ItemMerger.merge([copy(.file, id: a, at: 1), copy(.file, id: b, at: 2)])
    #expect(items.count == 2, "content is never a merge key")
  }

  @Test func oneDualMessageIsOneItemWithBothChannels() {
    let items = ItemMerger.merge([copy(.file, id: a), copy(.commline, id: a)])
    #expect(items.count == 1, "the same Mail-Id on two channels is one item")
    #expect(items.first?.channels == [.file, .commline], "channels listed file first")
    #expect(items.first?.verified == true, "a commline copy makes the sender authenticated")
    #expect(items.first?.conflict == false, "identical copies do not conflict")
  }

  @Test func itemsComeOldestFirst() {
    let items = ItemMerger.merge([copy(.file, id: b, at: 5), copy(.commline, id: a, at: 2)])
    #expect(items.map(\.key.value) == [a, b], "ordered by the earliest copy time")
  }

  @Test func sameMailIDWithDifferentBodyIsAConflictAndKeepsBothCopies() {
    let items = ItemMerger.merge([
      copy(.file, id: a, body: "one"), copy(.commline, id: a, body: "two"),
    ])
    #expect(items.count == 1, "still one item by key")
    #expect(items.first?.conflict == true, "different bodies are a conflict")
    #expect(items.first?.copies.count == 2, "both copies are kept, nothing merged away")
  }

  @Test func differentSubjectOrTagIsAConflict() {
    let subject = ItemMerger.merge([copy(.file, id: a), copy(.commline, id: a, subject: "x")])
    #expect(subject.first?.conflict == true, "different subject")
    let tag = ItemMerger.merge([copy(.file, id: a), copy(.commline, id: a, tag: "U")])
    #expect(tag.first?.conflict == true, "different tag")
  }

  @Test func lineEndingsAndTrailingWhitespaceAreNotAConflict() {
    let items = ItemMerger.merge([
      copy(.file, id: a, body: "line\r\nnext\n\n"), copy(.commline, id: a, body: "line\nnext"),
    ])
    #expect(items.first?.conflict == false, "normalised bodies are equal")
  }

  @Test func resolvedSendersThatDisagreeAreAConflict() {
    let items = ItemMerger.merge([
      copy(.file, id: a, from: "alice"), copy(.commline, id: a, from: "bob"),
    ])
    #expect(items.first?.conflict == true, "header role and authenticated sender differ")
    let unresolved = ItemMerger.merge([
      copy(.file, id: a, from: "RAW", resolved: false), copy(.commline, id: a, from: "bob"),
    ])
    #expect(unresolved.first?.conflict == false, "an unresolved name proves nothing")
  }

  @Test func unreadBodiesAreNotCompared() {
    let items = ItemMerger.merge([copy(.file, id: a, body: nil), copy(.commline, id: a, body: "x")])
    #expect(items.first?.conflict == false, "only copies with a body are compared")
  }
}
