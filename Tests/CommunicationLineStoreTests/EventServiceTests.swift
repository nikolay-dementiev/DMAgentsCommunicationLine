import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// Who sees which events, and how a page is cut, on real stores.
@Suite struct EventServiceTests {
  private func service(_ fixture: MessagingFixture, frameBytes: Int = 2_097_152) -> EventService {
    EventService(
      store: SQLiteEventStore(store: fixture.identity.store),
      rights: SQLiteRightsStore(store: fixture.identity.store),
      authenticator: fixture.identity.service, clock: fixture.clock, frameBytes: frameBytes)
  }

  private func positions(_ page: EventPage) -> [Int64] { page.events.map(\.position) }

  @Test func test_page_refusesTheOwnerToken() throws {
    let fixture = try MessagingFixture()

    #expect(throws: IdentityError.principalCredentialRequired, "events are for an agent") {
      _ = try service(fixture).page(token: fixture.owner, after: 0)
    }
  }

  @Test func test_page_showsTheMailOfTheCallerSentOrReceived_andNothingOfOthers() throws {
    let fixture = try MessagingFixture()
    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer, "one")
    try fixture.mail(from: fixture.alphaPeerToken, to: fixture.alphaHead, "two")
    try fixture.mail(from: fixture.alphaHeadToken, to: fixture.alpha, "three")

    let own = try service(fixture).page(token: fixture.alphaToken, after: 0)
    let peer = try service(fixture).page(token: fixture.alphaPeerToken, after: 0)
    let outsider = try service(fixture).page(token: fixture.betaToken, after: 0)

    #expect(positions(own) == [1, 3], "alpha wrote the first and received the third")
    #expect(positions(peer) == [1, 2], "the peer received the first and wrote the second")
    #expect(outsider.events.isEmpty, "another family sees nothing without a grant")
    #expect(own.through == 3, "everything up to the head was looked at, readable or not")
    #expect(outsider.through == 3, "also for a caller that reads nothing")
    #expect(outsider.head == 3, "the head is the highest position")
  }

  @Test func test_page_carriesTheWholeMessageWithItsBody() throws {
    let fixture = try MessagingFixture()
    let id = try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer, "subject")

    let page = try service(fixture).page(token: fixture.alphaPeerToken, after: 0)

    let stored = try #require(try fixture.store.message(id: id))
    #expect(page.events.first?.content == .message(stored), "the same message `read` shows")
  }

  @Test func test_page_showsAnAcknowledgementOnlyWhereTheMessageIsReadable() throws {
    let fixture = try MessagingFixture()
    let readable = try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer, "mine")
    let hidden = try fixture.mail(from: fixture.alphaPeerToken, to: fixture.alphaHead, "theirs")
    try fixture.messages.acknowledge(token: fixture.alphaPeerToken, messageID: readable)
    try fixture.messages.acknowledge(token: fixture.alphaHeadToken, messageID: hidden)

    let page = try service(fixture).page(token: fixture.alphaToken, after: 0)

    #expect(positions(page) == [1, 3], "the message and the acknowledgement of its recipient")
    guard case .acknowledged(let recipient, _, let message)? = page.events.last?.content else {
      Issue.record("the last event of alpha is an acknowledgement")
      return
    }
    #expect(recipient == fixture.alphaPeer.id, "the acknowledgement names its recipient")
    #expect(message.id == readable, "and its message")
  }

  @Test func test_page_afterAGrantIsRevoked_hidesWhatItOpened() throws {
    let fixture = try MessagingFixture()
    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer, "one")
    let grant = try fixture.rights.addReadGrant(
      reader: .principal(fixture.beta.id), target: .family("A"), expiresAt: nil,
      ownerToken: fixture.owner)

    let opened = try service(fixture).page(token: fixture.betaToken, after: 0)
    try fixture.rights.revokeReadGrant(id: grant, ownerToken: fixture.owner)
    let closed = try service(fixture).page(token: fixture.betaToken, after: 0)

    #expect(positions(opened) == [1], "a family grant opens mail sent by that family")
    #expect(closed.events.isEmpty, "rights are checked when the event is read")
  }

  @Test func test_page_aGlobalGrantOpensEverything_andAnExpiredOneNothing() throws {
    let fixture = try MessagingFixture()
    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer, "one")
    _ = try fixture.rights.addReadGrant(
      reader: .principal(fixture.beta.id), target: .global,
      expiresAt: fixture.clock.now().addingTimeInterval(60), ownerToken: fixture.owner)

    let before = try service(fixture).page(token: fixture.betaToken, after: 0)
    fixture.clock.instant = fixture.clock.instant.addingTimeInterval(61)
    let after = try service(fixture).page(token: fixture.betaToken, after: 0)

    #expect(positions(before) == [1], "a global grant opens all mail")
    #expect(after.events.isEmpty, "a grant that ran out opens nothing")
  }

  @Test func test_page_namesEveryPrincipalOfTheEvents() throws {
    let fixture = try MessagingFixture()
    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer, "one")

    let page = try service(fixture).page(token: fixture.alphaToken, after: 0)

    #expect(
      page.names[fixture.alpha.id]
        == PrincipalName(family: "A", name: "alpha", role: fixture.alpha.role),
      "the sender is named")
    #expect(page.names[fixture.alphaPeer.id]?.name == "alpha peer", "the recipient is named")
    #expect(page.names.count == 2, "only the principals of the page")
  }

  @Test func test_page_afterTheHighestPositionIsTheCaughtUpPosition_andHigherIsUnknown() throws {
    let fixture = try MessagingFixture()
    let empty = try service(fixture).page(token: fixture.alphaToken, after: 0)
    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer, "one")

    let atHead = try service(fixture).page(token: fixture.alphaToken, after: 1)

    #expect(empty.events.isEmpty && empty.through == 0 && empty.head == 0, "an empty store")
    #expect(atHead.events.isEmpty, "nothing after the head")
    #expect(atHead.through == 1, "the position to continue from is the head")
    #expect(
      throws: EventsError.positionUnknown(requested: 2, head: 1),
      "a position the store never gave"
    ) {
      _ = try service(fixture).page(token: fixture.alphaToken, after: 2)
    }
  }

  @Test func test_page_cutByTheFrame_endsBeforeTheEventThatDoesNotFit() throws {
    let fixture = try MessagingFixture()
    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer, "one")
    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer, "two")
    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer, "three")
    // The room of the frame beside its reserve holds one such message and not two.
    let small = service(fixture, frameBytes: 65_536 + 3_000)

    let first = try small.page(token: fixture.alphaToken, after: 0)
    let second = try small.page(token: fixture.alphaToken, after: first.through)

    #expect(positions(first) == [1], "one message fits")
    #expect(first.through == 1, "the page ends before the event that did not fit")
    #expect(positions(second) == [2], "the next page starts right after")
  }

  @Test func test_page_alwaysReturnsOneReadableEvent_evenWhenItAloneIsTooLargeForTheRoom() throws {
    let fixture = try MessagingFixture()
    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer, "one")
    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer, "two")

    let page = try service(fixture, frameBytes: 0).page(token: fixture.alphaToken, after: 0)

    #expect(positions(page) == [1], "one event, else the reader would never move on")
    #expect(page.through == 1, "and the page ends with it")
  }

  @Test func test_page_skipsAMessageThatRetentionIsRemoving() throws {
    let fixture = try MessagingFixture()
    let id = try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer, "old")
    try fixture.messages.acknowledge(token: fixture.alphaPeerToken, messageID: id)
    try fixture.identity.raw().execute("DELETE FROM deliveries")

    let page = try service(fixture).page(token: fixture.alphaToken, after: 0)

    #expect(page.events.isEmpty, "a message without deliveries is on its way out of the store")
    #expect(page.through == 2, "and its positions were looked at")
  }
}
