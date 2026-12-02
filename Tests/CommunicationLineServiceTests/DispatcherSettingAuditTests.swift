import CommunicationLineService
import CommunicationLineWire
import Foundation
import Testing

/// `setting.audit` answers pages of the settings audit trail to the owner.
struct DispatcherSettingAuditTests {
  private struct World {
    let fixture: ServiceFixture
    let owner: String
    let alpha: (id: String, token: String)
    let observer: String
  }

  private func makeWorld() throws -> World {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    return World(
      fixture: fixture, owner: owner,
      alpha: try fixture.enrol(owner: owner, family: "A", name: "alpha"),
      observer: try fixture.string(fixture.call("observer.issue", token: owner), "token"))
  }

  private func change(
    _ world: World, _ key: String, _ value: Int64, scope: String = "global", subject: String? = nil
  ) {
    var arguments: [String: WireValue] = [
      "key": .string(key), "scope": .string(scope), "value": .integer(value),
    ]
    if let subject { arguments["subject"] = .string(subject) }
    #expect(world.fixture.call("setting.set", token: world.owner, arguments).isSuccess, "set")
  }

  private func document(_ response: WireResponse) throws -> [String: WireValue] {
    guard case .object(let fields)? = response.result else {
      throw AuditFailure.shape("\(String(describing: response))")
    }
    return fields
  }

  private enum AuditFailure: Error { case shape(String) }

  @Test func test_everyChange_appearsOnceWithItsFields_inTheOrderItHappened() throws {
    let world = try makeWorld()
    change(world, "health.threshold", 900)
    change(world, "health.threshold", 600, scope: "family", subject: "A")
    change(world, "health.threshold", 800)
    change(world, "health.threshold", 120, scope: "principal", subject: world.alpha.id)

    let fields = try document(world.fixture.call("setting.audit", token: world.owner))

    #expect(fields["version"] == .integer(1), "version")
    #expect(fields["next"] == .null, "next is present and null after the last page")
    guard case .array(let records)? = fields["records"] else { throw AuditFailure.shape("records") }
    #expect(records.count == 4, "one record per change")
    guard case .object(let first) = records[0], case .object(let second) = records[1],
      case .object(let third) = records[2], case .object(let fourth) = records[3],
      case .integer(let firstID)? = first["id"], case .integer(let secondID)? = second["id"]
    else { throw AuditFailure.shape("record objects") }
    #expect(firstID < secondID, "ids ascend")
    #expect(first["actor"] == .string("owner"), "the actor")
    #expect(first["key"] == .string("health.threshold"), "the key")
    #expect(first["scope"] == .string("global"), "the scope")
    #expect(first["subject"] == .null, "no subject for global")
    #expect(first["old_value"] == .null, "no old value for the first change")
    #expect(first["new_value"] == .integer(900), "the new value")
    #expect(second["scope"] == .string("family") && second["subject"] == .string("A"), "family")
    #expect(third["old_value"] == .integer(900), "the second global change names the first")
    #expect(third["new_value"] == .integer(800), "and its new value")
    #expect(fourth["subject"] == .string(world.alpha.id), "principal subject")
    guard case .integer? = first["at_ms"] else { throw AuditFailure.shape("at_ms") }
  }

  @Test func test_paging_followsTheCursor_andTheKeyFilterApplies() throws {
    let world = try makeWorld()
    change(world, "health.threshold", 900)
    change(world, "messaging.page_size", 5)
    change(world, "health.threshold", 800)

    let first = try document(
      world.fixture.call("setting.audit", token: world.owner, ["limit": .integer(2)]))
    guard case .integer(let cursor)? = first["next"] else { throw AuditFailure.shape("next") }
    let second = try document(
      world.fixture.call("setting.audit", token: world.owner, ["after": .integer(cursor)]))
    let filtered = try document(
      world.fixture.call(
        "setting.audit", token: world.owner, ["key": .string("health.threshold")]))

    guard case .array(let one)? = first["records"], case .array(let two)? = second["records"],
      case .array(let only)? = filtered["records"]
    else { throw AuditFailure.shape("records") }
    #expect(one.count == 2, "the limit bounds the page")
    #expect(two.count == 1, "the rest follows the cursor")
    #expect(second["next"] == .null, "the last page has a null cursor")
    #expect(only.count == 2, "the key filter keeps the two health.threshold changes")
  }

  @Test func test_refusals() throws {
    let world = try makeWorld()

    #expect(
      world.fixture.call("setting.audit", token: world.alpha.token).failure?.code == .ownerRequired,
      "a principal")
    #expect(
      world.fixture.call("setting.audit", token: world.observer).failure?.code == .ownerRequired,
      "the observer")
    #expect(
      world.fixture.call("setting.audit", token: nil).failure?.code == .tokenRequired, "no token")
    #expect(
      world.fixture.call("setting.audit", token: world.owner, ["key": .string("no.such")])
        .failure?.code == .unknownKey, "an unknown key")
    for bad in [0, 101] as [Int64] {
      #expect(
        world.fixture.call("setting.audit", token: world.owner, ["limit": .integer(bad)])
          .failure?.code == .invalidPageLimit, "limit \(bad)")
    }
    #expect(
      world.fixture.call("setting.audit", token: world.owner, ["after": .string("x")])
        .failure?.code == .badRequest, "a cursor that is not an integer")
  }

  @Test func test_theKeyIsTheOnlyTargetOfTheActivityRecord() throws {
    let world = try makeWorld()
    _ = world.fixture.call(
      "setting.audit", token: world.owner, ["key": .string("health.threshold")])

    let text = String(
      describing: world.fixture.call("activity.list", token: world.owner).result)

    #expect(text.contains("setting.audit"), "recorded")
    #expect(text.contains("health.threshold"), "the key is the target")
  }
}

/// The page that documents the audit trail is the document the service answers.
struct SettingAuditPageTests {
  private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  private func documentedFields() throws -> Set<String> {
    let text = try String(
      contentsOf: Self.root.appendingPathComponent("docs/settings.md"), encoding: .utf8)
    let section = try #require(
      text.components(separatedBy: "## The settings audit document").dropFirst().first?
        .components(separatedBy: "\n## ").first, "the section exists")
    return Set(
      section.split(separator: "\n").compactMap { line -> String? in
        guard line.hasPrefix("| `"), let end = line.dropFirst(3).firstIndex(of: "`") else {
          return nil
        }
        return String(line.dropFirst(3)[..<end])
      })
  }

  @Test func test_theDocumentAndItsTable_nameTheSameFields_inBothDirections() throws {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    _ = fixture.call(
      "setting.set", token: owner, ["key": .string("health.threshold"), "value": .integer(900)])
    guard case .object(let document)? = fixture.call("setting.audit", token: owner).result,
      case .array(let records)? = document["records"], case .object(let record)? = records.first
    else { throw DocumentFailure.shape }
    let found = Set(document.keys).union(record.keys.map { "records[].\($0)" })

    let documented = try documentedFields()

    #expect(
      found.subtracting(documented).isEmpty,
      "every field of the document is in the table: \(found.subtracting(documented))")
    #expect(
      documented.subtracting(found).isEmpty,
      "every field of the table is in the document: \(documented.subtracting(found))")
  }

  private enum DocumentFailure: Error { case shape }
}
