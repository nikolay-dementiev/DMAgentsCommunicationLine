import AgentMailDomain
import Testing

private func copy(
  _ channel: ChannelID, id: String, subject: String = "s", body: String? = "b",
  from: String = "peer", resolved: Bool = true, tag: String = "T", at: Int = 1, line: Int? = nil
) -> ChannelCopy {
  ChannelCopy(
    channel: channel, key: ItemKey(mailID: id),
    reference: line.map(String.init) ?? "r-\(id)", from: from,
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

  /// A header time is another writer's clock; the cursor moves by lines.
  @Test func itemsOfTheFileKeepItsOrderWhateverTheirTimesSay() {
    let items = ItemMerger.merge([copy(.file, id: b, at: 9), copy(.file, id: a, at: 1)])
    #expect(items.map(\.key.value) == [b, a], "the order the channel gave")
  }

  @Test func aCommlineOnlyItemTakesItsPlaceByTimeAndTheFileWinsATie() {
    let c = "33333333-3333-3333-3333-333333333333"
    let items = ItemMerger.merge([
      copy(.file, id: a, at: 5), copy(.file, id: b, at: 3),
      copy(.commline, id: c, at: 4),
    ])
    #expect(items.map(\.key.value) == [c, a, b], "before the first file item that is later")
    let tie = ItemMerger.merge([copy(.file, id: b, at: 4), copy(.commline, id: a, at: 4)])
    #expect(tie.map(\.key.value) == [b, a], "the file item first")
  }

  @Test func commlineItemsOfOneMomentKeepTheOrderOfTheService() {
    let items = ItemMerger.merge([copy(.commline, id: b), copy(.commline, id: a)])
    #expect(items.map(\.key.value) == [b, a], "not the order of the Mail-Id")
  }

  @Test func aJoinedItemHasThePlaceOfItsFileCopy() {
    let items = ItemMerger.merge([
      copy(.file, id: a, at: 5), copy(.file, id: b, at: 6), copy(.commline, id: b, at: 1),
    ])
    #expect(items.map(\.key.value) == [a, b], "its commline time does not move it up")
  }

  /// The line is the place in the file; which channel is listed first says nothing about it.
  @Test func joinedItemsFollowTheirFileLinesEvenWhenCommlineComesFirst() {
    let items = ItemMerger.merge([
      copy(.commline, id: b), copy(.commline, id: a),
      copy(.file, id: a, line: 9), copy(.file, id: b, line: 10),
    ])
    #expect(items.map(\.key.value) == [a, b], "line 9 before line 10")
    #expect(items.map(\.channels) == [[.file, .commline], [.file, .commline]], "still joined")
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

  @Test func copiesOfDifferentSendersAreNeverOneItem() {
    let claimed = ItemMerger.merge([
      copy(.file, id: a, from: "alice"), copy(.commline, id: a, from: "bob"),
    ])
    #expect(claimed.count == 2, "a header naming another sender is another message")
    let unresolved = ItemMerger.merge([
      copy(.file, id: a, from: "RAW", resolved: false), copy(.commline, id: a, from: "bob"),
    ])
    #expect(unresolved.count == 2, "an unresolved name is not taken for a known sender")
  }

  @Test func theSenderIsNamedOnlyWhereAMailIDHasSeveral() {
    let items = ItemMerger.naming(
      ItemMerger.merge([
        copy(.file, id: a, from: "alice", at: 1), copy(.commline, id: a, from: "bob", at: 2),
        copy(.file, id: b, from: "alice", at: 3),
      ]))
    #expect(items.map(\.shownKey) == ["\(a)@alice", "\(a)@bob", b], "names that tell them apart")
  }

  @Test func unreadBodiesAreNotCompared() {
    let items = ItemMerger.merge([copy(.file, id: a, body: nil), copy(.commline, id: a, body: "x")])
    #expect(items.first?.conflict == false, "only copies with a body are compared")
  }
}
