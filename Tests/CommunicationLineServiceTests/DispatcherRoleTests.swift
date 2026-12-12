import CommunicationLineWire
import Foundation
import Testing

/// The role on the wire: an optional free label, shown as a string or null.
struct DispatcherRoleTests {
  private func create(
    _ fixture: ServiceFixture, _ owner: String, name: String, role: WireValue?
  ) -> WireResponse {
    var arguments = ["family": WireValue.string("ops"), "name": .string(name)]
    arguments["role"] = role
    return fixture.call("principal.create", token: owner, arguments)
  }

  @Test func test_principalCreate_takesAnyLabelOrNone() throws {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()

    let labelled = create(fixture, owner, name: "a", role: .string("reviewer"))
    let omitted = create(fixture, owner, name: "b", role: nil)
    let null = create(fixture, owner, name: "c", role: .null)

    #expect(try fixture.string(labelled, "role") == "reviewer", "any label is kept")
    #expect(try fixture.field(omitted, "role") == .null, "an omitted role is null")
    #expect(try fixture.field(null, "role") == .null, "null counts as omitted")
  }

  @Test(arguments: [WireValue.string(""), .string("a`b"), .integer(3)])
  func test_principalCreate_refusesAnUnusableLabel(role: WireValue) throws {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()

    let response = create(fixture, owner, name: "a", role: role)

    #expect(!response.isSuccess, "an empty, unsafe or non-text label is refused")
  }

  @Test func test_principalList_putsNoLabelFirstThenSortsByLabel() throws {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    for (name, role) in [("z-name", "writer"), ("b-name", "editor"), ("y-name", nil)] {
      _ = try fixture.enrol(owner: owner, family: "ops", name: name, role: role)
    }

    let result = fixture.call("principal.list", token: owner)

    guard case .array(let entries) = try fixture.field(result, "principals") else {
      Issue.record("the listing is an array")
      return
    }
    let roles = entries.map { entry -> WireValue? in
      if case .object(let fields) = entry { return fields["role"] }
      return nil
    }
    #expect(roles == [.null, .string("editor"), .string("writer")], "null first, then by label")
  }

  @Test func test_principalList_andItsFieldTable_listTheSameFieldsWithTheSameTypes() throws {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    _ = try fixture.enrol(owner: owner, family: "ops", name: "a")
    _ = try fixture.enrol(owner: owner, family: "ops", name: "b", role: nil)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let page = try String(contentsOf: root.appendingPathComponent("docs/cli.md"), encoding: .utf8)
    let section = page.components(separatedBy: "## Principal list").dropFirst().first ?? ""
    var listed: [String: Set<String>] = [:]
    for line in (section.components(separatedBy: "\n## ").first ?? "").split(separator: "\n")
    where line.hasPrefix("| `") {
      let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
      listed[cells[0].trimmingCharacters(in: CharacterSet(charactersIn: "`"))] = Set(
        cells[1].components(separatedBy: " or "))
    }

    guard
      case .array(let entries) = try fixture.field(
        fixture.call("principal.list", token: owner), "principals")
    else {
      Issue.record("the listing is an array")
      return
    }
    var produced: [String: Set<String>] = [:]
    for case .object(let fields) in entries {
      for (name, value) in fields {
        switch value {
        case .null: produced[name, default: []].insert("null")
        case .bool: produced[name, default: []].insert("boolean")
        case .integer: produced[name, default: []].insert("integer")
        case .string: produced[name, default: []].insert("string")
        default: produced[name, default: []].insert("other")
        }
      }
    }

    #expect(Set(produced.keys) == Set(listed.keys), "the same fields: \(listed.keys.sorted())")
    for (name, types) in produced {
      #expect(types.isSubset(of: listed[name] ?? []), "\(name) is \(types.sorted())")
    }
    #expect(listed["role"] == ["string", "null"], "the role is a string or null")
  }
}
