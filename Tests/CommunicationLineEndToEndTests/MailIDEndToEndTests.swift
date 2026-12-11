import Foundation
import Testing

/// The Mail-Id through the real `commline` and `commline-service` processes.
struct MailIDEndToEndTests {
  private let mailID = "9F2C4B7E-1A3D-4E5F-8A6B-0C1D2E3F4A5B"
  private let lower = "9f2c4b7e-1a3d-4e5f-8a6b-0c1d2e3f4a5b"

  @Test func test_manyProcessesSendOneMailID_exactlyOneIsStored_andTheRestAreRefusedWithExit7()
    async throws
  {
    let world = try await EndToEndWorld.make()
    let sender = try await world.enrol(family: "A", name: "sender")
    let target = try await world.enrol(family: "A", name: "target")

    let sends = try (0..<8).map { index in
      try world.spawn(
        [
          "send", "--to", target.id, "--subject", "race-\(index)", "--body", "b",
          "--mail-id", mailID,
        ], token: sender.token)
    }
    let statuses = try await sequentially(sends) { await $0.waitForExit(seconds: 30) }

    #expect(statuses.filter { $0 == 0 }.count == 1, "exactly one send is stored: \(statuses)")
    #expect(statuses.filter { $0 == 7 }.count == 7, "the others exit 7: \(statuses)")
    for (index, send) in sends.enumerated() where statuses[index] == 7 {
      #expect(
        send.standardError.contains("duplicate_mail_id"),
        "send \(index) names the code: \(send.standardError)")
    }
    #expect(try await world.inboxIDs(of: target).count == 1, "one message reached the target")
  }

  @Test func test_theMailID_travelsThroughSendInboxAndRead() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")

    let sent = try await world.run(
      [
        "send", "--to", bob.id, "--subject", "hello", "--body", "text", "--mail-id", mailID,
        "--json",
      ], token: alice.token)
    let document = try #require(
      JSONSerialization.jsonObject(with: Data(sent.out.utf8)) as? [String: Any],
      "send --json prints one object: \(sent.out)")
    let id = try #require(document["id"] as? String, "the document has the message id")

    #expect(sent.status == 0, "the send succeeded: \(sent.err)")
    #expect(document["version"] as? Int == 1, "the document is version 1")
    #expect(document["mail_id"] as? String == lower, "the Mail-Id comes back in lower case")

    let inbox = try await world.run(["inbox"], token: bob.token)
    let columns = inbox.out.split(separator: "\n").first.map {
      $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    }
    #expect(columns?.count == 5, "five columns: \(inbox.out)")
    #expect(columns?.first == id && columns?.last == lower, "the id first, the Mail-Id last")

    let read = try await world.run(["read", id], token: bob.token)
    #expect(read.out.contains("Subject: hello\nMail-Id: \(lower)\n\ntext"), "read shows it")

    let other = try await world.run(
      ["send", "--to", alice.id, "--subject", "s", "--body", "b", "--mail-id", mailID],
      token: bob.token)
    #expect(other.status == 0, "another sender may use the same Mail-Id: \(other.err)")
    let again = try await world.run(
      ["send", "--to", bob.id, "--subject", "s", "--body", "b", "--mail-id", lower],
      token: alice.token)
    #expect(again.status == 7, "the first sender may not use it twice: \(again.err)")
    let malformed = try await world.run(
      ["send", "--to", bob.id, "--subject", "s", "--body", "b", "--mail-id", "nope"],
      token: alice.token)
    #expect(malformed.status == 7, "a malformed one is refused: \(malformed.err)")
    #expect(malformed.err.contains("invalid_mail_id"), "and named: \(malformed.err)")
  }
}
