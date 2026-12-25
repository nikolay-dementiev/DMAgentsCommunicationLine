import CommunicationLineWire
import Foundation
import Testing

/// The documents an agent reads from `send`, `inbox`, `read` and `wait` are a contract. These tests
/// hold what the service produces against `docs/agent-documents.md` in both directions, and pin
/// every field name, so a renamed or dropped field fails the build.
struct AgentDocumentContractTests {
  private struct Entry {
    let types: Set<String>
    let isOptional: Bool
  }

  /// The field tables of the page, by the name in the heading above each (`### send`).
  private static func documented() throws -> [String: [String: Entry]] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let text = try String(
      contentsOf: root.appendingPathComponent("docs/agent-documents.md"), encoding: .utf8)
    var tables: [String: [String: Entry]] = [:]
    var current: String?
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      if line.hasPrefix("### ") {
        current = line.dropFirst(4).trimmingCharacters(in: CharacterSet(charactersIn: "` "))
        continue
      }
      if line.hasPrefix("## ") { current = nil }
      guard let name = current, line.hasPrefix("| `") else { continue }
      let cells = line.split(separator: "|", omittingEmptySubsequences: false).map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      guard cells.count >= 4 else { continue }
      let path = cells[1].trimmingCharacters(in: CharacterSet(charactersIn: "`"))
      var type = cells[2]
      let isOptional = type.hasSuffix("(optional)")
      if isOptional {
        type = String(type.dropLast("(optional)".count)).trimmingCharacters(in: .whitespaces)
      }
      tables[name, default: [:]][path] = Entry(
        types: Set(type.components(separatedBy: " or ")), isOptional: isOptional)
    }
    return tables
  }

  private static func typeName(_ value: WireValue) -> String {
    switch value {
    case .null: return "null"
    case .bool: return "bool"
    case .integer: return "integer"
    case .string: return "string"
    case .array: return "array"
    case .object: return "object"
    }
  }

  private static func flatten(
    _ value: WireValue, path: String, into found: inout [String: Set<String>]
  ) {
    switch value {
    case .object(let fields):
      for (name, field) in fields {
        let child = path.isEmpty ? name : path + "." + name
        found[child, default: []].insert(typeName(field))
        flatten(field, path: child, into: &found)
      }
    case .array(let items):
      for item in items {
        if case .object = item {
          flatten(item, path: path + "[]", into: &found)
        } else {
          found[path + "[]", default: []].insert(typeName(item))
        }
      }
    default:
      break
    }
  }

  /// One send, then the other three documents about it, each as the service answers it.
  private struct Documents {
    let sent: WireValue
    let inbox: WireValue
    let read: WireValue
    let wait: WireValue
    /// The `whoami` answers: a principal with live grants of every kind, the owner and the two
    /// credentials of programs.
    let whoami: [WireValue]
    let mailID: String
  }

  private func documents() throws -> Documents {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    let alice = try fixture.enrol(owner: owner, family: "A", name: "alice")
    let bob = try fixture.enrol(owner: owner, family: "A", name: "bob")
    let mailID = "9f2c4b7e-1a3d-4e5f-8a6b-0c1d2e3f4a5b"
    let sent = fixture.call(
      "send", token: alice.token,
      [
        "to": .array([.string(bob.id)]), "subject": .string("s"), "body": .string("b"),
        "mail_id": .string(mailID),
      ])
    let id = try fixture.string(sent, "id")
    func result(_ response: WireResponse) throws -> WireValue {
      guard case .object? = response.result else { throw POSIXError(.EIO) }
      return response.result ?? .null
    }
    _ = fixture.call(
      "grant.add", token: owner,
      [
        "reader_kind": .string("principal"), "reader": .string(bob.id),
        "target_kind": .string("family"), "target": .string("B"),
        "expires_at_ms": .integer(4_000_000_000_000),
      ])
    _ = fixture.call(
      "grant.add", token: owner,
      [
        "reader_kind": .string("family"), "reader": .string("A"), "target_kind": .string("global"),
      ])
    let plain = try fixture.enrol(owner: owner, family: "A", name: "carol", role: nil)
    let observer = try fixture.string(fixture.call("observer.issue", token: owner), "token")
    let starter = try fixture.string(fixture.call("starter.issue", token: owner), "token")
    return Documents(
      sent: try result(sent),
      inbox: try result(fixture.call("inbox", token: bob.token)),
      read: try result(fixture.call("read", token: bob.token, ["id": .string(id)])),
      wait: try result(fixture.call("wait", token: bob.token, ["timeout": .integer(0)])),
      whoami: try [bob.token, owner, observer, starter, plain.token].map {
        try result(fixture.call("whoami", token: $0))
      },
      mailID: mailID)
  }

  @Test func test_theDocuments_andTheFieldTables_listTheSameFieldsWithTheSameTypes() throws {
    let tables = try Self.documented()
    let produced = try documents()
    let byName: [String: [WireValue]] = [
      "send": [produced.sent], "inbox": [produced.inbox], "read": [produced.read],
      "wait": [produced.wait], "whoami": produced.whoami,
    ]

    var problems: [String] = []
    for (name, documents) in byName.sorted(by: { $0.key < $1.key }) {
      let table = tables[name] ?? [:]
      var found: [String: Set<String>] = [:]
      for document in documents { Self.flatten(document, path: "", into: &found) }
      for (path, types) in found.sorted(by: { $0.key < $1.key }) {
        guard let entry = table[path] else {
          problems.append("\(name): \(path) is in the document but not in the page")
          continue
        }
        if !types.isSubset(of: entry.types) {
          problems.append(
            "\(name): \(path) is \(types.sorted()), the page says \(entry.types.sorted())")
        }
      }
      for (path, entry) in table.sorted(by: { $0.key < $1.key })
      where !entry.isOptional && found[path] == nil {
        problems.append("\(name): \(path) is in the page but not in the document")
      }
      #expect(!table.isEmpty, "the page has a field table for \(name)")
    }
    #expect(problems.isEmpty, "the documents and docs/agent-documents.md differ: \(problems)")
  }

  @Test func test_everyDocument_carriesItsVersion_andTheFieldsAreExactlyThese() throws {
    let produced = try documents()
    func keys(_ value: WireValue) -> Set<String> {
      if case .object(let fields) = value { return Set(fields.keys) }
      return []
    }
    guard case .object(let inbox) = produced.inbox, case .array(let entries)? = inbox["entries"],
      let entry = entries.first
    else {
      Issue.record("the inbox lists the message")
      return
    }

    #expect(keys(produced.sent) == ["version", "id", "mail_id"], "send fields")
    #expect(keys(produced.inbox) == ["version", "entries", "next"], "inbox fields")
    #expect(
      keys(entry) == ["id", "mail_id", "sender", "subject", "created_at_ms"], "inbox entry fields")
    #expect(
      keys(produced.read) == [
        "version", "id", "mail_id", "sender", "family", "recipients", "subject", "body",
        "created_at_ms",
      ], "read fields")
    #expect(keys(produced.wait) == ["version", "outcome"], "wait fields")
    for (index, document) in produced.whoami.enumerated() {
      #expect(
        keys(document) == [
          "version", "kind", "principal_id", "family", "role", "name", "listening_since_ms",
          "pending", "rights",
        ], "whoami fields of caller \(index)")
      guard case .object(let fields) = document, case .object(let rights)? = fields["rights"]
      else { continue }
      #expect(
        Set(rights.keys) == ["operations", "send_to_families", "read_grants"],
        "whoami rights fields of caller \(index)")
    }
    for (name, document) in [
      ("send", produced.sent), ("inbox", produced.inbox), ("read", produced.read),
      ("wait", produced.wait),
    ] {
      guard case .object(let fields) = document else { continue }
      #expect(fields["version"] == .integer(1), "\(name) is version 1")
    }
  }

  @Test func test_theOperationsOfEachKind_areThoseTheWhoamiPageListsForIt() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let text = try String(
      contentsOf: root.appendingPathComponent("docs/agent-documents.md"), encoding: .utf8)
    var listed: [String: [String]] = [:]
    for line in text.split(separator: "\n") where line.hasPrefix("| kind `") {
      let cells = line.split(separator: "|", omittingEmptySubsequences: false).map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      guard cells.count >= 3 else { continue }
      let kind = cells[1].dropFirst("kind `".count).dropLast()
      listed[String(kind)] = cells[2].split(separator: ",").map {
        $0.trimmingCharacters(in: CharacterSet(charactersIn: "` "))
      }
    }
    let produced = try documents().whoami

    for document in produced {
      guard case .object(let fields) = document, case .string(let kind)? = fields["kind"],
        case .object(let rights)? = fields["rights"],
        case .array(let operations)? = rights["operations"]
      else {
        Issue.record("a whoami document has a kind and operations")
        continue
      }
      let names = operations.compactMap { value -> String? in
        if case .string(let name) = value { return name }
        return nil
      }
      #expect(listed[kind] == names, "the page lists the operations of \(kind) as the service does")
    }
    #expect(
      Set(listed.keys) == ["principal", "owner", "observer", "starter"], "a row for every kind")
  }

  @Test func test_theMailID_isTheSameInEveryDocument() throws {
    let produced = try documents()
    guard case .object(let sent) = produced.sent, case .object(let read) = produced.read,
      case .object(let inbox) = produced.inbox, case .array(let entries)? = inbox["entries"],
      case .object(let entry)? = entries.first
    else {
      Issue.record("the documents are objects")
      return
    }

    #expect(sent["mail_id"] == .string(produced.mailID), "send answers with the Mail-Id")
    #expect(entry["mail_id"] == .string(produced.mailID), "the inbox lists it")
    #expect(read["mail_id"] == .string(produced.mailID), "read shows it")
  }

  @Test func test_aSendWithoutAMailID_answersWithTheMessageIDAsMailID() throws {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    let alice = try fixture.enrol(owner: owner, family: "A", name: "alice")
    let bob = try fixture.enrol(owner: owner, family: "A", name: "bob")
    let arguments: [String: WireValue] = [
      "to": .array([.string(bob.id)]), "subject": .string("s"), "body": .string("b"),
    ]

    let first = fixture.call("send", token: alice.token, arguments)
    let second = fixture.call("send", token: alice.token, arguments)

    #expect(
      try fixture.string(first, "mail_id") == fixture.string(first, "id"),
      "the Mail-Id is the message id")
    #expect(
      try fixture.string(first, "mail_id") != fixture.string(second, "mail_id"),
      "two sends without a Mail-Id differ")
  }

  @Test func test_theMailIDArgument_isCheckedOnTheWire() throws {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    let alice = try fixture.enrol(owner: owner, family: "A", name: "alice")
    let bob = try fixture.enrol(owner: owner, family: "A", name: "bob")
    func send(_ mailID: WireValue) -> WireResponse {
      fixture.call(
        "send", token: alice.token,
        [
          "to": .array([.string(bob.id)]), "subject": .string("s"), "body": .string("b"),
          "mail_id": mailID,
        ])
    }

    #expect(send(.integer(5)).failure?.code == .badRequest, "a number is not a Mail-Id")
    #expect(send(.string("not-a-uuid")).failure?.code == .invalidMailID, "a malformed one")
    #expect(send(.null).isSuccess, "null counts as missing")
    let id = "9f2c4b7e-1a3d-4e5f-8a6b-0c1d2e3f4a5b"
    #expect(send(.string(id)).isSuccess, "a UUID is accepted")
    #expect(send(.string(id.uppercased())).failure?.code == .duplicateMailID, "a repeat")
    #expect(
      WireErrorCode.duplicateMailID.errorClass == .invalidInput
        && WireErrorCode.invalidMailID.errorClass == .invalidInput, "both are invalid input")
  }
}
