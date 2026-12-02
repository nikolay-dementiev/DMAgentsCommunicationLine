import CommunicationLineCLI
import CommunicationLineWire
import Foundation
import Testing

struct SettingAuditCommandTests {
  private let store = ["--store", "/tmp/cl-store"]

  private func run(
    _ arguments: [String],
    answer: @escaping @Sendable (WireRequest) throws -> WireResponse = { _ in .success() }
  ) -> (status: Int32, harness: CLIHarness) {
    let harness = CLIHarness(stdin: "tok-0123456789\n", answer: answer)
    return (harness.run(store + arguments), harness)
  }

  private static func record(
    _ id: Int64, scope: String = "global", subject: WireValue = .null, old: WireValue = .null,
    new: WireValue = .integer(7)
  ) -> WireValue {
    .object([
      "id": .integer(id), "at_ms": .integer(1_700_000_000_000 + id), "actor": .string("owner"),
      "key": .string("health.threshold"), "scope": .string(scope), "subject": subject,
      "old_value": old, "new_value": new,
    ])
  }

  private static func page(_ ids: [Int64], next: Int64?) -> WireValue {
    .object([
      "version": .integer(1), "records": .array(ids.map { record($0) }),
      "next": next.map { .integer($0) } ?? .null,
    ])
  }

  private static let pages: @Sendable (WireRequest) throws -> WireResponse = { request in
    switch request.arguments["after"] {
    case nil: return .success(page([1, 2], next: 2))
    case .integer(2)?: return .success(page([3, 4], next: 4))
    default: return .success(page([5], next: nil))
    }
  }

  // MARK: - One page

  @Test func test_audit_sendsTheKeyTheCursorAndTheLimit() {
    let outcome = run(
      ["setting", "audit", "--key", "health.threshold", "--after", "3", "--limit", "5"]
    ) { _ in .success(Self.page([], next: nil)) }

    let request = outcome.harness.connection.requests.first
    #expect(outcome.status == 0, "the command succeeds")
    #expect(request?.operation == "setting.audit", "the operation")
    #expect(request?.arguments["key"] == .string("health.threshold"), "the key")
    #expect(request?.arguments["after"] == .integer(3), "the cursor")
    #expect(request?.arguments["limit"] == .integer(5), "the limit")
  }

  @Test func test_audit_withoutOptions_sendsNoArguments() {
    let outcome = run(["setting", "audit"]) { _ in .success(Self.page([], next: nil)) }

    #expect(outcome.harness.connection.requests.first?.arguments.isEmpty == true, "none")
  }

  @Test func test_audit_printsOneLinePerRecord_andTheCursorLine() {
    let outcome = run(["setting", "audit"]) { _ in
      .success(
        .object([
          "version": .integer(1),
          "records": .array([
            Self.record(1),
            Self.record(
              2, scope: "family", subject: .string("A"), old: .integer(7), new: .integer(9)),
          ]), "next": .integer(2),
        ]))
    }

    #expect(
      outcome.harness.standardOutput
        == """
        1\t1700000000001\towner\thealth.threshold\tglobal\t\t\t7
        2\t1700000000002\towner\thealth.threshold\tfamily\tA\t7\t9
        next: 2

        """,
      "id, at_ms, actor, key, scope, subject, old and new value; empty for null; the cursor last")
  }

  @Test func test_audit_json_isTheDocumentOfTheService_withNextAlwaysThere() throws {
    let outcome = run(["--json", "setting", "audit"]) { _ in .success(Self.page([1], next: nil)) }

    let decoded = try JSONSerialization.jsonObject(with: Data(outcome.harness.standardOutput.utf8))
    let object = try #require(decoded as? [String: Any], "an object")
    #expect(object["version"] as? Int == 1, "version")
    #expect((object["records"] as? [[String: Any]])?.count == 1, "the record")
    #expect(object["next"] is NSNull, "next is present and null")
  }

  @Test func test_audit_refusals_exitWithTheirClass() {
    let notOwner = run(["setting", "audit"]) { _ in
      .failure(code: .ownerRequired, message: "the owner token is required")
    }
    let unknownKey = run(["setting", "audit", "--key", "no.such"]) { _ in
      .failure(code: .unknownKey, message: "no setting no.such")
    }

    #expect(notOwner.status == CommandExitStatus.permission.rawValue, "owner_required is class 5")
    #expect(unknownKey.status == CommandExitStatus.notFound.rawValue, "unknown_key is class 6")
    #expect(notOwner.harness.standardOutput.isEmpty, "nothing printed on a refusal")
  }

  @Test func test_audit_badOptions_areUsageErrors_andAskNothing() {
    for arguments in [
      ["setting", "audit", "--limit", "0"], ["setting", "audit", "--after", "x"],
      ["setting", "audit", "extra"], ["setting", "audit", "--all", "--after", "3"],
    ] {
      let outcome = run(arguments)
      #expect(outcome.status == CommandExitStatus.usage.rawValue, "\(arguments): usage")
      #expect(outcome.harness.connection.requests.isEmpty, "\(arguments): no request")
    }
  }

  // MARK: - --all

  @Test func test_all_followsTheCursorUntilThereIsNoMore_andPrintsEveryRecordWithoutNext() {
    let outcome = run(["setting", "audit", "--all", "--limit", "2"], answer: Self.pages)

    #expect(outcome.status == 0, "the command succeeds")
    #expect(
      outcome.harness.connection.requests.map { $0.arguments["after"] }
        == [nil, .integer(2), .integer(4)], "one request per page, after the cursor before")
    #expect(
      outcome.harness.connection.requests.allSatisfy { $0.arguments["limit"] == .integer(2) },
      "the limit is the size of every page")
    #expect(
      outcome.harness.standardOutput.split(separator: "\n").map { $0.split(separator: "\t")[0] }
        == ["1", "2", "3", "4", "5"], "the records of every page, in order")
    #expect(!outcome.harness.standardOutput.contains("next:"), "no cursor line at the end")
  }

  @Test func test_all_json_isTheDocumentWithEveryRecordAndANullCursor() throws {
    let outcome = run(["--json", "setting", "audit", "--all"], answer: Self.pages)

    let decoded = try JSONSerialization.jsonObject(with: Data(outcome.harness.standardOutput.utf8))
    let object = try #require(decoded as? [String: Any], "an object")
    let records = try #require(object["records"] as? [[String: Any]], "the records")
    #expect(records.compactMap { $0["id"] as? Int } == [1, 2, 3, 4, 5], "all pages")
    #expect(object["next"] is NSNull, "nothing follows")
  }

  @Test func test_all_aFailureOnALaterPage_printsNothingAndFails() {
    let outcome = run(["setting", "audit", "--all"]) { request in
      if request.arguments["after"] == nil { return .success(Self.page([1], next: 1)) }
      return .failure(code: .tokenRevoked, message: "the token was revoked")
    }

    #expect(outcome.status != 0, "the failure is the exit status")
    #expect(outcome.harness.standardOutput.isEmpty, "no half list on standard output")
  }

  /// A service that answers the pages in `pages` one per request, and then ends the list, so a
  /// guard that lets a bad cursor through ends with success and output, never with a hang.
  private static func scripted(
    _ pages: [(ids: [Int64], next: Int64?)]
  ) -> @Sendable (WireRequest) throws -> WireResponse {
    let counter = RequestCounter()
    return { _ in
      let index = counter.next()
      guard index < pages.count else { return .success(page([], next: nil)) }
      return .success(page(pages[index].ids, next: pages[index].next))
    }
  }

  private final class RequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int {
      lock.withLock {
        defer { count += 1 }
        return count
      }
    }
  }

  private func expectRefused(
    _ pages: [(ids: [Int64], next: Int64?)], reason: String, requests: Int, _ what: String
  ) {
    let outcome = run(["setting", "audit", "--all"], answer: Self.scripted(pages))

    #expect(
      outcome.status == CommandExitStatus.protocolError.rawValue, "\(what): the protocol status")
    #expect(outcome.harness.standardOutput.isEmpty, "\(what): nothing on standard output")
    #expect(outcome.harness.standardError.contains(reason), "\(what): the reason is named")
    #expect(outcome.harness.connection.requests.count == requests, "\(what): where it stops")
  }

  @Test func test_all_aCursorEqualToTheOneSent_stopsWithTheProtocolStatus() {
    expectRefused(
      [([1], 7), ([2], 7), ([3], 9)], reason: "did not advance the setting audit cursor",
      requests: 2, "equal cursor")
  }

  @Test func test_all_aCursorThatGoesBack_stopsWithTheProtocolStatus() {
    expectRefused(
      [([1], 7), ([2], 5), ([3], 9)], reason: "did not advance the setting audit cursor",
      requests: 2, "cursor that goes back")
  }

  @Test func test_all_anEmptyPageThatStillHasACursor_stopsWithTheProtocolStatus() {
    expectRefused(
      [([1], 7), ([], 9), ([3], 11)], reason: "an empty setting audit page with a cursor",
      requests: 2, "empty page with a cursor")
    expectRefused(
      [([], 3), ([3], 5)], reason: "an empty setting audit page with a cursor", requests: 1,
      "empty first page with a cursor")
  }

  @Test func test_all_aCursorThatIsNotAnInteger_isAProtocolError() {
    let outcome = run(["setting", "audit", "--all"]) { _ in
      .success(
        .object([
          "version": .integer(1), "records": .array([Self.record(1)]), "next": .string("42"),
        ]))
    }

    #expect(outcome.status == CommandExitStatus.protocolError.rawValue, "not the last page")
    #expect(outcome.harness.standardOutput.isEmpty, "nothing printed")
  }

  @Test func test_all_aRecordThatIsNotAnObject_isAProtocolError() {
    let outcome = run(["setting", "audit", "--all"]) { _ in
      .success(
        .object([
          "version": .integer(1), "records": .array([Self.record(1), .integer(7)]),
          "next": .null,
        ]))
    }

    #expect(
      outcome.status == CommandExitStatus.protocolError.rawValue, "a bad record is not dropped")
    #expect(outcome.harness.standardOutput.isEmpty, "nothing printed")
  }

  @Test func test_all_aRecordWithAnIdThatIsAString_isAProtocolError_notABlankColumn() {
    let outcome = run(["setting", "audit", "--all"]) { _ in
      .success(
        .object([
          "version": .integer(1),
          "records": .array([
            .object([
              "id": .string("1"), "at_ms": .integer(1), "actor": .string("owner"),
              "key": .string("k"), "scope": .string("global"), "subject": .null,
              "old_value": .null, "new_value": .integer(1),
            ])
          ]), "next": .null,
        ]))
    }

    #expect(outcome.status == CommandExitStatus.protocolError.rawValue, "refused")
    #expect(outcome.harness.standardOutput.isEmpty, "nothing printed")
  }

  @Test func test_aMalformedDocument_isAProtocolError_forOnePageToo() {
    let documents: [(String, WireValue)] = [
      ("version 2", .object(["version": .integer(2), "records": .array([]), "next": .null])),
      ("no records", .object(["version": .integer(1), "next": .null])),
      (
        "an id that is a string",
        .object([
          "version": .integer(1),
          "records": .array([
            .object([
              "id": .string("1"), "at_ms": .integer(1), "actor": .string("owner"),
              "key": .string("k"), "scope": .string("global"), "subject": .null,
              "old_value": .null, "new_value": .integer(1),
            ])
          ]), "next": .null,
        ])
      ),
    ]
    for (name, document) in documents {
      let outcome = run(["setting", "audit"]) { _ in .success(document) }
      #expect(outcome.status == CommandExitStatus.protocolError.rawValue, "\(name) is refused")
      #expect(outcome.harness.standardOutput.isEmpty, "\(name) prints nothing")
    }
  }
}
