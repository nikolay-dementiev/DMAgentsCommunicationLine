import CommunicationLineCLI
import CommunicationLineWire
import Foundation
import Testing

struct InboxAllCommandTests {
  private let store = ["--store", "/tmp/cl-store"]

  private func run(
    _ arguments: [String],
    answer: @escaping @Sendable (WireRequest) throws -> WireResponse
  ) -> (status: Int32, harness: CLIHarness) {
    let harness = CLIHarness(stdin: "tok-0123456789\n", answer: answer)
    return (harness.run(store + arguments), harness)
  }

  private static func entry(_ id: String) -> WireValue {
    .object([
      "id": .string(id), "sender": .string("s"), "created_at_ms": .integer(1),
      "subject": .string("subject \(id)"), "mail_id": .null,
    ])
  }

  private static func page(_ ids: [String], next: Int64?) -> WireValue {
    .object([
      "version": .integer(1), "entries": .array(ids.map(entry)),
      "next": next.map { .integer($0) } ?? .null,
    ])
  }

  /// Three pages: after nothing, after 2 and after 4.
  private static let pages: @Sendable (WireRequest) throws -> WireResponse = { request in
    switch request.arguments["after"] {
    case nil: return .success(page(["a", "b"], next: 2))
    case .integer(2)?: return .success(page(["c", "d"], next: 4))
    default: return .success(page(["e"], next: nil))
    }
  }

  @Test func test_all_followsTheCursorUntilThereIsNoMore_andPrintsEveryEntryWithoutNext() {
    let outcome = run(["inbox", "--all"], answer: Self.pages)

    #expect(outcome.status == 0, "the command succeeds")
    #expect(
      outcome.harness.connection.requests.map { $0.arguments["after"] }
        == [nil, .integer(2), .integer(4)],
      "one request per page, each after the cursor of the page before")
    #expect(
      outcome.harness.standardOutput.split(separator: "\n").map { $0.split(separator: "\t")[0] }
        == ["a", "b", "c", "d", "e"],
      "the entries of every page, in order")
    #expect(!outcome.harness.standardOutput.contains("next:"), "no cursor line at the end")
  }

  @Test func test_all_exactlyOnePage_isOneRequest() {
    let outcome = run(["inbox", "--all"]) { _ in .success(Self.page(["a"], next: nil)) }

    #expect(outcome.harness.connection.requests.count == 1, "no second request")
    #expect(outcome.harness.standardOutput.hasPrefix("a\t"), "the one entry")
  }

  @Test func test_all_emptyInbox_printsNothing_andSucceeds() {
    let outcome = run(["inbox", "--all"]) { _ in .success(Self.page([], next: nil)) }

    #expect(outcome.status == 0, "an empty inbox is not a failure")
    #expect(outcome.harness.standardOutput.isEmpty, "nothing to print")
  }

  @Test func test_all_aFailureOnTheSecondPage_printsNothingAndFails() {
    let outcome = run(["inbox", "--all"]) { request in
      if request.arguments["after"] == nil { return .success(Self.page(["a"], next: 1)) }
      return .failure(code: .tokenRevoked, message: "the token was revoked")
    }

    #expect(outcome.status != 0, "the failure is the exit status")
    #expect(outcome.harness.standardOutput.isEmpty, "no half list on standard output")
    #expect(outcome.harness.standardError.contains("the token was revoked"), "the message")
  }

  @Test func test_all_aCursorThatDoesNotAdvance_stopsWithTheProtocolStatus() {
    let outcome = run(["inbox", "--all"]) { _ in .success(Self.page(["a"], next: 7)) }

    #expect(
      outcome.status == CommandExitStatus.protocolError.rawValue,
      "a service that loops is a protocol error")
    #expect(outcome.harness.standardOutput.isEmpty, "nothing printed")
    #expect(
      outcome.harness.standardError.contains("did not advance the inbox cursor"), "the reason")
    #expect(outcome.harness.connection.requests.count == 2, "it stops at the repeated cursor")
  }

  @Test func test_all_withAfter_isAUsageError_andAsksNothing() {
    let outcome = run(["inbox", "--all", "--after", "3"], answer: Self.pages)

    #expect(outcome.status == CommandExitStatus.usage.rawValue, "exit status 2")
    #expect(outcome.harness.connection.requests.isEmpty, "no request is made")
    #expect(
      outcome.harness.standardError.contains("--all cannot be combined with --after"),
      "the message names the two options: \(outcome.harness.standardError)")
  }

  @Test func test_all_json_isTheInboxDocumentWithEveryEntryAndNoCursor() throws {
    let outcome = run(["--json", "inbox", "--all"], answer: Self.pages)

    let decoded = try JSONSerialization.jsonObject(with: Data(outcome.harness.standardOutput.utf8))
    let object = try #require(decoded as? [String: Any], "an object")
    let entries = try #require(object["entries"] as? [[String: Any]], "the entries")
    #expect(object["version"] as? Int == 1, "the inbox document version")
    #expect(entries.compactMap { $0["id"] as? String } == ["a", "b", "c", "d", "e"], "all pages")
    #expect(object["next"] is NSNull, "no cursor: nothing follows")
  }

  @Test func test_withoutAll_inboxStillReturnsOnePageAndItsCursor() {
    let outcome = run(["inbox"], answer: Self.pages)

    #expect(outcome.harness.connection.requests.count == 1, "one request")
    #expect(outcome.harness.standardOutput.hasSuffix("next: 2\n"), "the cursor line stays")
  }

  @Test func test_all_aCursorThatIsNotAnInteger_isAProtocolError_notTheEndOfTheList() {
    let outcome = run(["inbox", "--all"]) { _ in
      .success(
        .object([
          "version": .integer(1), "entries": .array([Self.entry("a")]), "next": .string("42"),
        ]))
    }

    #expect(
      outcome.status == CommandExitStatus.protocolError.rawValue,
      "a malformed cursor is not the last page")
    #expect(outcome.harness.standardOutput.isEmpty, "nothing printed")
  }

  @Test func test_all_anEntryThatIsNotAnObject_isAProtocolError() {
    let outcome = run(["inbox", "--all"]) { _ in
      .success(
        .object([
          "version": .integer(1), "entries": .array([Self.entry("a"), .integer(7)]),
          "next": .null,
        ]))
    }

    #expect(
      outcome.status == CommandExitStatus.protocolError.rawValue, "a bad entry is not dropped")
    #expect(outcome.harness.standardOutput.isEmpty, "nothing printed")
  }
}
