import CommunicationLineService
import CommunicationLineWire
import Foundation
import Testing

/// `start_rule.list` and `grant.list` keep revoked rows for ever, so both can outgrow a frame.
struct DispatcherListPageTests {
  struct List: Sendable {
    let operation: String
    let key: String
  }

  static let lists = [
    List(operation: "start_rule.list", key: "rules"),
    List(operation: "grant.list", key: "grants"),
  ]

  /// Forty rows of each list, then a service that writes the smallest frame.
  private func makeWorld() throws -> (ServiceFixture, ServiceRuntime, owner: String) {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    let reader = try fixture.enrol(owner: owner, family: "A", name: "reader")
    for number in 1...40 {
      let other = try fixture.enrol(owner: owner, family: "B", name: "other\(number)")
      let rule = fixture.call(
        "start_rule.add", token: owner,
        [
          "agent": .string(reader.id), "kind": .string("wake"),
          "source_principal": .string(other.id),
        ])
      let grant = fixture.call(
        "grant.add", token: owner,
        [
          "reader_kind": .string("principal"), "reader": .string(reader.id),
          "target_kind": .string("principal"), "target": .string(other.id),
        ])
      #expect(rule.isSuccess && grant.isSuccess, "a row of each list: \(rule) \(grant)")
    }
    let set = fixture.call(
      "setting.set", token: owner,
      ["key": .string("service.frame_max"), "value": .integer(4096)])
    #expect(set.isSuccess, "the smallest frame: \(set)")
    // The frame is read when the service opens its store.
    return (fixture, try ServiceRuntime.open(storeFolder: fixture.folder), owner)
  }

  private func fields(_ response: WireResponse) -> [String: WireValue] {
    guard case .object(let fields)? = response.result else {
      Issue.record("an object is answered: \(response)")
      return [:]
    }
    return fields
  }

  private func ids(_ fields: [String: WireValue], _ key: String) -> [WireValue] {
    guard case .array(let rows)? = fields[key] else { return [] }
    return rows.compactMap { if case .object(let row) = $0 { row["id"] } else { nil } }
  }

  @Test(arguments: lists)
  func test_aClientThatAsksForPages_readsEveryRowInFramesThatFit(list: List) throws {
    // The fixture is held to the end: when it goes, its store goes with it.
    let (fixture, small, owner) = try makeWorld()
    defer { withExtendedLifetime(fixture) {} }
    var seen: [WireValue] = []
    var after: WireValue = .integer(0)
    var pages = 0

    while after != .null, pages <= 40 {
      let response = small.dispatcher.handle(
        WireRequest(token: owner, operation: list.operation, arguments: ["after": after]))
      #expect(try WireCoding.encode(response).count <= 4096, "the page fits")
      seen += ids(fields(response), list.key)
      after = fields(response)["next"] ?? .null
      pages += 1
    }

    #expect(seen.count == 40, "every row once: \(seen.count)")
    #expect(Set(seen.map { "\($0)" }).count == 40, "and no row twice")
    #expect(pages > 1, "more than one page: \(pages)")
  }

  @Test(arguments: lists)
  func test_aClientThatAsksAsBefore_getsTheWholeListAndNoCursor(list: List) throws {
    let (fixture, _, owner) = try makeWorld()

    let response = fixture.call(list.operation, token: owner)

    #expect(ids(fields(response), list.key).count == 40, "never a silent part of the list")
    #expect(fields(response)["next"] == nil, "the answer has the shape it had")
  }
}
