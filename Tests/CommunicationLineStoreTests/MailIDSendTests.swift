import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Dispatch
import Foundation
import Testing

/// The Mail-Id a sender gives a message: its form, its assignment and its uniqueness per sender.
@Suite struct MailIDSendTests {
  private let upper = "9F2C4B7E-1A3D-4E5F-8A6B-0C1D2E3F4A5B"
  private let lower = "9f2c4b7e-1a3d-4e5f-8a6b-0c1d2e3f4a5b"

  @Test func test_send_withAMailID_storesItLowerCaseAndReturnsIt() throws {
    let fixture = try MessagingFixture()

    let sent = try fixture.messages.send(
      token: fixture.alphaToken, to: [fixture.alphaPeer.id], subject: "s", body: "b", mailID: upper)

    #expect(sent.mailID.rawValue == lower, "the answer carries the lower case form")
    let stored = try #require(try fixture.store.message(id: sent.id))
    #expect(stored.mailID.rawValue == lower, "the stored message carries it too")
  }

  @Test func test_send_withoutAMailID_givesTheMessageItsOwnID_andTwoSendsDiffer() throws {
    let fixture = try MessagingFixture()

    let first = try fixture.messages.send(
      token: fixture.alphaToken, to: [fixture.alphaPeer.id], subject: "s", body: "b", mailID: nil)
    let second = try fixture.messages.send(
      token: fixture.alphaToken, to: [fixture.alphaPeer.id], subject: "s", body: "b", mailID: nil)

    #expect(first.mailID.rawValue == first.id.rawValue, "the Mail-Id is the message id")
    #expect(second.mailID.rawValue == second.id.rawValue, "also for the second one")
    #expect(first.mailID != second.mailID, "two sends without a Mail-Id never collide")
  }

  @Test func test_send_aMalformedMailID_isRefused_andNothingIsStored() throws {
    let fixture = try MessagingFixture()
    let malformed = [
      "", "{\(lower)}", lower.replacingOccurrences(of: "-", with: ""), " \(lower)", "\(lower) ",
      "\(lower)\n", "\(lower)0", String(lower.dropLast()), "zf2c4b7e-1a3d-4e5f-8a6b-0c1d2e3f4a5b",
      "urn:uuid:\(lower)",
    ]

    for text in malformed {
      #expect(throws: MessageError.invalidMailID, "\(text.debugDescription) is refused") {
        _ = try fixture.messages.send(
          token: fixture.alphaToken, to: [fixture.alphaPeer.id], subject: "s", body: "b",
          mailID: text)
      }
    }
    #expect(try fixture.count("messages") == 0, "no message")
    #expect(try fixture.count("deliveries") == 0, "no delivery")
    #expect(fixture.recorder.signals.isEmpty, "no waiter is woken")
  }

  @Test func test_send_aSecondMessageWithTheSameMailID_isADuplicate_andLeavesNoTrace() throws {
    let fixture = try MessagingFixture()
    _ = try fixture.messages.send(
      token: fixture.alphaToken, to: [fixture.alphaPeer.id], subject: "s", body: "b", mailID: lower)
    let pending = try fixture.identity.raw().integer(
      "SELECT count FROM pending_counts WHERE recipient = '\(fixture.alphaPeer.id.rawValue)'")

    #expect(throws: MessagingError.duplicateMailID(try MailID(parsing: lower)), "same case") {
      _ = try fixture.messages.send(
        token: fixture.alphaToken, to: [fixture.alphaPeer.id], subject: "x", body: "y",
        mailID: lower)
    }
    #expect(throws: MessagingError.duplicateMailID(try MailID(parsing: lower)), "other case") {
      _ = try fixture.messages.send(
        token: fixture.alphaToken, to: [fixture.alphaPeer.id], subject: "x", body: "y",
        mailID: upper)
    }

    #expect(try fixture.count("messages") == 1, "only the first message is stored")
    #expect(try fixture.count("deliveries") == 1, "only its delivery")
    #expect(
      try fixture.identity.raw().integer(
        "SELECT count FROM pending_counts WHERE recipient = '\(fixture.alphaPeer.id.rawValue)'")
        == pending, "the pending count did not move")
    #expect(fixture.recorder.signals.count == 1, "only the first send woke a waiter")
  }

  @Test func test_send_twoSendersMayUseTheSameMailID() throws {
    let fixture = try MessagingFixture()

    _ = try fixture.messages.send(
      token: fixture.alphaToken, to: [fixture.alphaPeer.id], subject: "s", body: "b", mailID: lower)
    _ = try fixture.messages.send(
      token: fixture.alphaPeerToken, to: [fixture.alpha.id], subject: "s", body: "b",
      mailID: lower)

    #expect(try fixture.count("messages") == 2, "both are stored")
  }

  @Test func test_send_checksRunInTheDocumentedOrder() throws {
    let fixture = try MessagingFixture()
    _ = try fixture.messages.send(
      token: fixture.alphaToken, to: [fixture.alphaPeer.id], subject: "s", body: "b", mailID: lower)

    let stranger = try #require(CredentialToken(bytes: [UInt8](repeating: 9, count: 32)))
    #expect(throws: IdentityError.unknownToken, "authentication comes before the Mail-Id") {
      _ = try fixture.messages.send(
        token: stranger, to: [fixture.alphaPeer.id], subject: "s",
        body: "b", mailID: "bad")
    }
    #expect(throws: MessageError.invalidMailID, "the form is checked before the send policy") {
      _ = try fixture.messages.send(
        token: fixture.alphaToken, to: [fixture.beta.id], subject: "s", body: "b", mailID: "bad")
    }
    #expect(
      throws: MessagingError.recipientRefused(fixture.beta.id),
      "the send policy is checked before the duplicate"
    ) {
      _ = try fixture.messages.send(
        token: fixture.alphaToken, to: [fixture.beta.id], subject: "s", body: "b", mailID: lower)
    }
  }

  @Test func test_send_manyConnectionsAtOnce_storeExactlyOne_andTheRestAreDuplicates() async throws
  {
    for _ in 0..<5 {
      let fixture = try MessagingFixture()
      let path = fixture.identity.scratch.storePath
      let callers = 8
      nonisolated(unsafe) let stores = try (0..<callers).map { _ in
        SQLiteMessageStore(
          store: try SQLiteStore.open(
            at: path, busyTimeoutMilliseconds: 10_000, migrations: SchemaMigrations.all))
      }
      let sender = fixture.alpha.id
      let recipient = fixture.alphaPeer.id
      let mail = try MailID(parsing: lower)
      let lock = NSLock()
      nonisolated(unsafe) var errors: [String] = []
      nonisolated(unsafe) var stored = 0

      await offPool {
        DispatchQueue.concurrentPerform(iterations: callers) { index in
          let message = OutgoingMessage(
            id: MessageID("race-\(index)"), mailID: mail, sender: sender, recipients: [recipient],
            subject: "s", body: "b", createdAt: Date(timeIntervalSince1970: 1_800_000_000))
          do {
            try stores[index].send(message) { _ in }
            lock.withLock { stored += 1 }
          } catch {
            lock.withLock { errors.append("\(error)") }
          }
        }
      }

      #expect(stored == 1, "exactly one send is stored, got \(stored)")
      #expect(
        errors.allSatisfy { $0 == "\(MessagingError.duplicateMailID(mail))" },
        "every other send is a duplicate, never an internal error: \(errors)")
      #expect(try fixture.count("messages") == 1, "one message in the database")
      #expect(try fixture.count("deliveries") == 1, "one delivery in the database")
    }
  }
}
