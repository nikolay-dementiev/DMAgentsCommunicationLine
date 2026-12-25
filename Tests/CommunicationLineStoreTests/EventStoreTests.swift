import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// The page read of the event store, on a real database file.
@Suite struct EventStoreTests {
  private struct Rig {
    let scratch: TemporaryDirectory
    let raw: RawDatabase
    let messages: SQLiteMessageStore
    let events: SQLiteEventStore

    init() throws {
      scratch = try TemporaryDirectory()
      let store = try SQLiteStore.open(
        at: scratch.storePath, busyTimeoutMilliseconds: 1000, migrations: SchemaMigrations.all)
      raw = try RawDatabase(path: scratch.storePath)
      try raw.execute(
        """
        INSERT INTO principals (id, family, role, display_name, enabled, created_at_ms)
        VALUES ('a', 'alpha', 'head', 'a', 1, 1), ('bob', 'alpha', 'agent', 'bob', 1, 2);
        INSERT INTO principals (id, family, role, display_name, enabled, created_at_ms)
        VALUES ('carol', 'alpha', NULL, 'carol', 1, 3);
        """)
      messages = SQLiteMessageStore(store: store, processes: TableProcesses())
      events = SQLiteEventStore(store: store)
    }

    /// Stores a message from `a` through the real send path; returns its id.
    @discardableResult
    func send(
      _ number: Int, to recipients: [String] = ["bob"], subject: String = "s", body: String = "b",
      atMilliseconds created: Int = 100
    ) throws -> MessageID {
      let id = MessageID("m\(number)")
      try messages.send(
        OutgoingMessage(
          id: id, mailID: MailID(stored: "mail-\(number)"), sender: PrincipalID("a"),
          recipients: recipients.map(PrincipalID.init), subject: subject, body: body,
          createdAt: Date(timeIntervalSince1970: Double(created) / 1000))
      ) { _ in }
      return id
    }

    func acknowledge(_ id: MessageID, by recipient: String, atMilliseconds time: Int) throws {
      _ = try messages.acknowledge(
        messageID: id, recipient: PrincipalID(recipient),
        at: Date(timeIntervalSince1970: Double(time) / 1000))
    }

    /// Deletes a message as retention does: once handled, deliveries first. The acknowledgement
    /// takes a position of its own before everything of the message is deleted.
    func remove(sequence: Int) throws {
      try raw.execute(
        "UPDATE deliveries SET state = 'acknowledged', acknowledged_at_ms = 1 "
          + "WHERE message_seq = \(sequence) AND state = 'pending'; "
          + "DELETE FROM deliveries WHERE message_seq = \(sequence); "
          + "DELETE FROM messages WHERE seq = \(sequence)")
    }
  }

  @Test func test_scan_ofAnEmptyStore_isEmptyAndItsHeadIsZero() throws {
    let rig = try Rig()

    let scan = try rig.events.scan(after: 0, limit: 10)

    #expect(scan.head == 0, "no position was ever given")
    #expect(scan.events.isEmpty, "no event")
    #expect(scan.through == 0, "everything up to the head was looked at")
  }

  @Test func test_scan_returnsMessagesAndAcknowledgementsInPositionOrderWithTheirMessage() throws {
    let rig = try Rig()
    let first = try rig.send(
      1, to: ["bob", "carol"], subject: "hello", body: "é€😀", atMilliseconds: 100)
    try rig.acknowledge(first, by: "carol", atMilliseconds: 250)

    let scan = try rig.events.scan(after: 0, limit: 10)

    #expect(scan.events.map(\.position) == [1, 2], "one event for the message, one for the ack")
    #expect(scan.events.map(\.kind).first == .message, "the message comes first")
    #expect(
      scan.events.map(\.kind).last
        == .acknowledged(
          recipient: PrincipalID("carol"), at: Date(timeIntervalSince1970: 0.25)),
      "the acknowledgement names its recipient and its time")
    let message = try #require(scan.events.first?.message)
    #expect(message.id == first, "the id")
    #expect(message.mailID == MailID(stored: "mail-1"), "the Mail-Id")
    #expect(message.sender == PrincipalID("a"), "the sender")
    #expect(message.family == "alpha", "the family of the sender")
    #expect(
      message.recipients == [PrincipalID("bob"), PrincipalID("carol")],
      "the recipients in the order of the deliveries")
    #expect(message.subject == "hello", "the subject")
    #expect(message.bodyBytes == 9, "the body in UTF-8 bytes, not characters")
    #expect(message.createdAt == Date(timeIntervalSince1970: 0.1), "the time of sending")
    #expect(
      scan.events.last?.message == message,
      "the acknowledgement carries the same message summary")
  }

  @Test func test_scan_after_returnsOnlyHigherPositions() throws {
    let rig = try Rig()
    try rig.send(1)
    try rig.send(2)
    try rig.send(3)

    let scan = try rig.events.scan(after: 1, limit: 10)

    #expect(scan.events.map(\.position) == [2, 3], "positions above 1 only")
    #expect(try rig.events.scan(after: 3, limit: 10).events.isEmpty, "nothing above the head")
  }

  @Test func test_scan_atItsLimit_endsAtTheLastEventItReturned() throws {
    let rig = try Rig()
    try rig.send(1)
    try rig.send(2)
    try rig.send(3)

    let cut = try rig.events.scan(after: 0, limit: 2)
    let whole = try rig.events.scan(after: 0, limit: 3)

    #expect(cut.events.map(\.position) == [1, 2], "two events")
    #expect(cut.head == 3, "the head is not cut")
    #expect(cut.through == 2, "only positions up to the last event were looked at")
    #expect(whole.through == 3, "a scan that ran out of events reached the head")
  }

  @Test func test_scan_head_survivesTheDeletionOfTheNewestMessage() throws {
    let rig = try Rig()
    try rig.send(1)
    try rig.send(2)
    try rig.remove(sequence: 2)

    let scan = try rig.events.scan(after: 0, limit: 10)

    #expect(scan.events.map(\.position) == [1], "the event of the deleted message is gone")
    #expect(scan.head == 3, "the highest position ever given, the handling of message 2, stays")
    #expect(scan.through == 3, "and a scan that ran out reaches it")
  }

  @Test func test_bodies_returnsTheBytesAsStored_andOmitsAGoneMessage() throws {
    let rig = try Rig()
    let body = "\u{FEFF}line\r\n with\u{0}nul  "
    try rig.send(1, body: body)
    try rig.send(2, body: "second")
    let scan = try rig.events.scan(after: 0, limit: 10)
    let sequences = scan.events.map(\.message.sequence)
    try #require(sequences.count == 2, "one event for each of the two messages")
    try rig.remove(sequence: Int(sequences[1]))

    let bodies = try rig.events.bodies(ofMessages: sequences)

    #expect(bodies[sequences[0]] == body, "byte order mark, CR, NUL and trailing spaces kept")
    #expect(bodies[sequences[1]] == nil, "a deleted message has no body")
    #expect(scan.events.first?.message.bodyBytes == body.utf8.count, "the size counts the NUL too")
  }

  @Test func test_names_describesEachPrincipalAndSkipsUnknownIds() throws {
    let rig = try Rig()

    let names = try rig.events.names(of: [PrincipalID("a"), PrincipalID("carol"), PrincipalID("x")])

    #expect(
      names[PrincipalID("a")] == PrincipalName(family: "alpha", name: "a", role: "head"),
      "family, name and role label")
    #expect(
      names[PrincipalID("carol")] == PrincipalName(family: "alpha", name: "carol", role: nil),
      "a principal without a label has a null role")
    #expect(names[PrincipalID("x")] == nil, "an id that names nobody is absent")
    #expect(try rig.events.names(of: []).isEmpty, "no ids, no query, no answer")
  }
}
