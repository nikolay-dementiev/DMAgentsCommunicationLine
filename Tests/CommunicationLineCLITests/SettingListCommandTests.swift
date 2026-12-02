import CommunicationLineCLI
import CommunicationLineWire
import Foundation
import Testing

struct SettingListCommandTests {
  private let store = ["--store", "/tmp/cl-store"]

  private func run(
    _ arguments: [String],
    answer: @escaping @Sendable (WireRequest) throws -> WireResponse = { _ in .success() }
  ) -> (status: Int32, harness: CLIHarness) {
    let harness = CLIHarness(stdin: "tok-0123456789\n", answer: answer)
    return (harness.run(store + arguments), harness)
  }

  private static func entry(
    key: String, type: String = "integer", unit: WireValue = .null, value: WireValue,
    source: String, stored: WireValue = .null
  ) -> WireValue {
    .object([
      "key": .string(key), "type": .string(type), "unit": unit, "default": value,
      "minimum": .null, "maximum": .null, "allowed_values": .null,
      "scopes": .array([.string("global")]), "description": .string("A setting."),
      "value": value, "source": .string(source), "stored": stored,
    ])
  }

  private static func document(_ entries: [WireValue]) -> WireValue {
    .object(["version": .integer(1), "settings": .array(entries)])
  }

  private static let principalDocument = document([
    entry(key: "a.flag", type: "boolean", value: .bool(true), source: "default"),
    entry(
      key: "b.limit", type: "duration", unit: .string("seconds"), value: .integer(600),
      source: "family"),
    entry(key: "c.mode", type: "enum", value: .string("fast"), source: "global"),
  ])

  private static let ownerDocument = document([
    entry(
      key: "b.limit", type: "duration", unit: .string("seconds"), value: .integer(900),
      source: "global",
      stored: .array([
        .object(["scope": .string("family"), "subject": .string("A"), "value": .integer(600)]),
        .object(["scope": .string("global"), "subject": .null, "value": .integer(900)]),
      ])),
    entry(
      key: "c.mode", type: "enum", value: .string("fast"), source: "default", stored: .array([])),
  ])

  @Test func test_settingList_asksForTheListWithNoArguments() {
    let outcome = run(["setting", "list"]) { _ in .success(Self.principalDocument) }

    #expect(outcome.status == 0, "the command succeeds")
    #expect(outcome.harness.connection.requests.first?.operation == "setting.list", "operation")
    #expect(outcome.harness.connection.requests.first?.arguments.isEmpty == true, "no arguments")
    #expect(outcome.harness.connection.requests.first?.token == "tok-0123456789", "the token")
  }

  @Test func test_settingList_printsOneLinePerKey_forAPrincipal() {
    let outcome = run(["setting", "list"]) { _ in .success(Self.principalDocument) }

    #expect(
      outcome.harness.standardOutput
        == """
        a.flag\ttrue\tdefault\tboolean\t
        b.limit\t600\tfamily\tduration\tseconds
        c.mode\tfast\tglobal\tenum\t

        """,
      "key, value, source, type and unit, tab separated; an empty unit stays empty")
  }

  @Test func test_settingList_printsTheStoredRowsAfterTheKeys_forTheOwner() {
    let outcome = run(["setting", "list"]) { _ in .success(Self.ownerDocument) }

    #expect(
      outcome.harness.standardOutput
        == """
        b.limit\t900\tglobal\tduration\tseconds
        c.mode\tfast\tdefault\tenum\t
        stored\tb.limit\tfamily\tA\t600
        stored\tb.limit\tglobal\t\t900

        """,
      "stored lines follow, with an empty subject for the global scope")
  }

  @Test func test_settingList_json_isTheDocumentOfTheService() throws {
    let outcome = run(["--json", "setting", "list"]) { _ in .success(Self.ownerDocument) }

    let decoded = try JSONSerialization.jsonObject(with: Data(outcome.harness.standardOutput.utf8))
    let object = try #require(decoded as? [String: Any], "an object")
    #expect(object["version"] as? Int == 1, "the version")
    #expect((object["settings"] as? [[String: Any]])?.count == 2, "both entries")
  }

  @Test func test_settingList_observerRefused_exitsWithThePermissionClass() {
    let outcome = run(["setting", "list"]) { _ in
      .failure(code: .ownerRequired, message: "the owner token is required")
    }

    #expect(outcome.status == CommandExitStatus.permission.rawValue, "owner_required is class 5")
    #expect(outcome.harness.standardOutput.isEmpty, "nothing on standard output")
  }

  @Test func test_settingList_takesNoPositionalAndNoOption() {
    #expect(
      run(["setting", "list", "extra"]).status == CommandExitStatus.usage.rawValue,
      "a positional it does not have")
    #expect(
      run(["setting", "list", "--family", "A"]).status == CommandExitStatus.usage.rawValue,
      "an option it does not have")
  }

  private static func broken(_ change: (inout [String: WireValue]) -> Void) -> WireValue {
    guard case .object(var fields) = ownerDocument else { return ownerDocument }
    change(&fields)
    return .object(fields)
  }

  @Test func test_settingList_aMalformedDocument_isAProtocolError_andPrintsNothing() {
    let documents: [(String, WireValue)] = [
      ("version 2", Self.broken { $0["version"] = .integer(2) }),
      ("no settings", Self.broken { $0["settings"] = nil }),
      ("settings not a list", Self.broken { $0["settings"] = .string("x") }),
      ("an entry that is not an object", Self.broken { $0["settings"] = .array([.integer(1)]) }),
      (
        "unknown source",
        Self.document([Self.entry(key: "k", value: .integer(1), source: "mars")])
      ),
      (
        "value is null",
        Self.document([Self.entry(key: "k", value: .null, source: "default")])
      ),
      (
        "stored is not a list",
        Self.document([
          Self.entry(key: "k", value: .integer(1), source: "default", stored: .string("x"))
        ])
      ),
      (
        "a stored row without scope",
        Self.document([
          Self.entry(
            key: "k", value: .integer(1), source: "default",
            stored: .array([.object(["subject": .null, "value": .integer(1)])]))
        ])
      ),
    ]

    for (name, document) in documents {
      let outcome = run(["setting", "list"]) { _ in .success(document) }
      #expect(
        outcome.status == CommandExitStatus.protocolError.rawValue, "\(name) is a protocol error")
      #expect(outcome.harness.standardOutput.isEmpty, "\(name) prints nothing")
    }
  }
}
