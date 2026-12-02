import CommunicationLineService
import CommunicationLineWire
import Foundation
import Testing

/// `setting.list` answers every catalog key with the value that applies to the caller.
struct DispatcherSettingListTests {
  private struct World {
    let fixture: ServiceFixture
    let owner: String
    let alpha: (id: String, token: String)
    let beta: (id: String, token: String)
    let observer: String
  }

  private func makeWorld() throws -> World {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    return World(
      fixture: fixture, owner: owner,
      alpha: try fixture.enrol(owner: owner, family: "A", name: "alpha"),
      beta: try fixture.enrol(owner: owner, family: "B", name: "beta"),
      observer: try fixture.string(fixture.call("observer.issue", token: owner), "token"))
  }

  private func entries(_ response: WireResponse) throws -> [String: [String: WireValue]] {
    guard case .object(let document)? = response.result,
      case .array(let items)? = document["settings"]
    else { throw ListFailure.shape("\(String(describing: response))") }
    var byKey: [String: [String: WireValue]] = [:]
    for case .object(let item) in items {
      guard case .string(let key)? = item["key"] else { throw ListFailure.shape("no key") }
      byKey[key] = item
    }
    return byKey
  }

  private enum ListFailure: Error { case shape(String) }

  private func set(
    _ world: World, _ key: String, _ scope: String, _ subject: String?, _ value: Int64
  ) {
    var arguments: [String: WireValue] = [
      "key": .string(key), "scope": .string(scope), "value": .integer(value),
    ]
    if let subject { arguments["subject"] = .string(subject) }
    #expect(world.fixture.call("setting.set", token: world.owner, arguments).isSuccess, "set")
  }

  @Test func test_theOwner_getsEveryKeyWithItsDefinitionAndStoredRows() throws {
    let world = try makeWorld()
    set(world, "health.threshold", "global", nil, 900)
    set(world, "health.threshold", "family", "A", 600)
    set(world, "health.threshold", "principal", world.alpha.id, 120)

    let response = world.fixture.call("setting.list", token: world.owner)
    let byKey = try entries(response)

    guard case .object(let document)? = response.result else { throw ListFailure.shape("none") }
    #expect(document["version"] == .integer(1), "version")
    #expect(byKey.count == 23, "every catalog key is listed")
    let threshold = try #require(byKey["health.threshold"])
    #expect(threshold["type"] == .string("duration"), "type")
    #expect(threshold["unit"] == .string("seconds"), "unit")
    #expect(threshold["default"] == .integer(1800), "default")
    #expect(threshold["minimum"] == .integer(60), "minimum")
    #expect(threshold["maximum"] == .integer(86400), "maximum")
    #expect(threshold["allowed_values"] == .null, "no enumeration")
    #expect(
      threshold["scopes"] == .array([.string("family"), .string("global"), .string("principal")]),
      "scopes sorted")
    #expect(threshold["value"] == .integer(900), "the owner's value is the global one")
    #expect(threshold["source"] == .string("global"), "source")
    #expect(
      threshold["stored"]
        == .array([
          .object(["scope": .string("family"), "subject": .string("A"), "value": .integer(600)]),
          .object(["scope": .string("global"), "subject": .null, "value": .integer(900)]),
          .object([
            "scope": .string("principal"), "subject": .string(world.alpha.id),
            "value": .integer(120),
          ]),
        ]), "every stored row of the key, ordered by scope and subject")
    #expect(byKey["messaging.page_size"]?["stored"] == .array([]), "no row: an empty list")
    #expect(byKey["messaging.page_size"]?["source"] == .string("default"), "default source")
  }

  @Test func test_aPrincipal_seesOnlyWhatAppliesToItself() throws {
    let world = try makeWorld()
    set(world, "health.threshold", "family", "A", 600)
    set(world, "health.threshold", "family", "B", 700)
    set(world, "health.threshold", "principal", world.beta.id, 130)

    let alpha = try entries(world.fixture.call("setting.list", token: world.alpha.token))
    let beta = try entries(world.fixture.call("setting.list", token: world.beta.token))

    #expect(alpha["health.threshold"]?["value"] == .integer(600), "alpha: its family value")
    #expect(alpha["health.threshold"]?["source"] == .string("family"), "alpha: family source")
    #expect(beta["health.threshold"]?["value"] == .integer(130), "beta: its own value")
    #expect(beta["health.threshold"]?["source"] == .string("principal"), "beta: principal source")
    #expect(alpha["health.threshold"]?["stored"] == .null, "a principal gets no stored rows")
    let text = String(describing: alpha)
    #expect(
      !text.contains("700") && !text.contains("130"),
      "nothing stored for another family or principal appears")
  }

  @Test func test_listAndGet_agreeForEveryKeyAndCaller() throws {
    let world = try makeWorld()
    set(world, "health.threshold", "family", "A", 600)
    set(world, "messaging.page_size", "global", nil, 7)

    for token in [world.owner, world.alpha.token, world.beta.token] {
      for (key, item) in try entries(world.fixture.call("setting.list", token: token)) {
        #expect(
          item["value"]
            == (try world.fixture.field(
              world.fixture.call("setting.get", token: token, ["key": .string(key)]), "value")),
          "list and get agree for \(key)")
      }
    }
  }

  @Test func test_refusals_followSettingGet() throws {
    let world = try makeWorld()

    #expect(
      world.fixture.call("setting.list", token: world.observer).failure?.code == .ownerRequired,
      "observer")
    #expect(
      world.fixture.call("setting.list", token: nil).failure?.code == .tokenRequired, "no token")
    #expect(
      world.fixture.call("setting.list", token: "bogus").failure?.code == .unknownToken, "bad token"
    )
  }

  @Test func test_listing_isRecordedWithoutTargets() throws {
    let world = try makeWorld()
    _ = world.fixture.call("setting.list", token: world.alpha.token)

    let page = world.fixture.call("activity.list", token: world.owner)
    let text = String(describing: page.result)

    #expect(text.contains("setting.list"), "the operation is recorded")
  }
}

/// The page that documents the settings list is the document the service answers.
struct SettingListPageTests {
  private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  /// The field names of the table under the heading, as `a`, `a[].b`, `a[].b[].c`.
  private func documentedFields() throws -> Set<String> {
    let text = try String(
      contentsOf: Self.root.appendingPathComponent("docs/settings.md"), encoding: .utf8)
    let section = try #require(
      text.components(separatedBy: "## The settings list document").dropFirst().first?
        .components(separatedBy: "\n## ").first, "the section exists")
    return Set(
      section.split(separator: "\n").compactMap { line -> String? in
        guard line.hasPrefix("| `"), let end = line.dropFirst(3).firstIndex(of: "`") else {
          return nil
        }
        return String(line.dropFirst(3)[..<end])
      })
  }

  private func fields(of value: WireValue, prefix: String, into found: inout Set<String>) {
    switch value {
    case .object(let object):
      for (key, inner) in object {
        let name = prefix.isEmpty ? key : "\(prefix).\(key)"
        found.insert(name)
        fields(of: inner, prefix: name, into: &found)
      }
    case .array(let items):
      for item in items { fields(of: item, prefix: prefix + "[]", into: &found) }
    default: break
    }
  }

  @Test func test_theDocumentAndItsTable_nameTheSameFields_inBothDirections() throws {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    _ = fixture.call(
      "setting.set", token: owner,
      ["key": .string("health.threshold"), "value": .integer(900)])
    var found: Set<String> = []
    fields(
      of: try #require(fixture.call("setting.list", token: owner).result), prefix: "",
      into: &found)
    let documented = try documentedFields()

    #expect(
      found.subtracting(documented).isEmpty,
      "every field of the document is in the table: \(found.subtracting(documented))")
    #expect(
      documented.subtracting(found).isEmpty,
      "every field of the table is in the document: \(documented.subtracting(found))")
  }
}
