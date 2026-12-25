import CommunicationLineService
import CommunicationLineWire
import Foundation
import Testing

/// `start.waiting`, the one list the starter reads.
struct DispatcherStartWaitingTests {
  private struct World {
    let fixture: ServiceFixture
    let owner: String
    let starter: String
    let sender: (id: String, token: String)

    /// An agent with a rule for the sender and one letter from it.
    @discardableResult
    func waitingAgent(_ name: String) throws -> (id: String, token: String) {
      let agent = try fixture.enrol(owner: owner, family: "A", name: name)
      let rule = fixture.call(
        "start_rule.add", token: owner,
        [
          "agent": .string(agent.id), "source_principal": .string(sender.id),
          "kind": .string("wake"),
        ])
      let sent = fixture.call(
        "send", token: sender.token,
        ["to": .array([.string(agent.id)]), "subject": .string("s"), "body": .string("b")])
      #expect(rule.isSuccess && sent.isSuccess, "\(name) waits")
      return agent
    }
  }

  private func makeWorld() throws -> World {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    let sender = try fixture.enrol(owner: owner, family: "A", name: "sender")
    let starter = try fixture.string(fixture.call("starter.issue", token: owner), "token")
    return World(fixture: fixture, owner: owner, starter: starter, sender: sender)
  }

  private func agents(_ response: WireResponse) -> [[String: WireValue]] {
    guard case .object(let fields)? = response.result, case .array(let entries)? = fields["agents"]
    else {
      Issue.record("start.waiting answers agents: \(String(describing: response))")
      return []
    }
    return entries.compactMap {
      if case .object(let entry) = $0 { return entry }
      return nil
    }
  }

  @Test func test_theStarter_getsWhoWaits_andNothingElseAboutThem() throws {
    let world = try makeWorld()
    let alpha = try world.waitingAgent("alpha")

    let response = world.fixture.call("start.waiting", token: world.starter)

    let entry = try #require(agents(response).first, "one entry")
    #expect(Set(entry.keys) == ["principal", "kinds", "count", "oldest_at_ms"], "nothing else")
    #expect(entry["principal"] == .string(alpha.id), "who")
    #expect(entry["kinds"] == .array([.string("wake")]), "what may be done")
    #expect(entry["count"] == .integer(1), "how many letters")
    #expect(try world.fixture.field(response, "next") == .null, "no more pages")
  }

  @Test func test_theOwnerAndAnAgent_areRefused() throws {
    let world = try makeWorld()

    let owner = world.fixture.call("start.waiting", token: world.owner)
    let agent = world.fixture.call("start.waiting", token: world.sender.token)

    #expect(owner.failure?.code.rawValue == "starter_required", "owner: \(owner)")
    #expect(agent.failure?.code.rawValue == "starter_required", "agent: \(agent)")
  }

  @Test func test_aPage_isContinuedByItsCursor() throws {
    let world = try makeWorld()
    let alpha = try world.waitingAgent("alpha")
    world.fixture.clock.advance(seconds: 60)
    let beta = try world.waitingAgent("beta")

    let first = world.fixture.call("start.waiting", token: world.starter, ["limit": .integer(1)])
    let cursor = try world.fixture.field(first, "next")
    let second = world.fixture.call(
      "start.waiting", token: world.starter, ["limit": .integer(1), "after": cursor])

    #expect(agents(first).map { $0["principal"] } == [.string(alpha.id)], "the oldest first")
    let oldest = try #require(agents(first).first?["oldest_at_ms"], "when")
    guard case .integer(let milliseconds) = oldest else {
      Issue.record("a time is a number")
      return
    }
    #expect(
      cursor == .string("\(milliseconds):\(alpha.id)"),
      "the cursor says nothing that the entry does not")
    #expect(agents(second).map { $0["principal"] } == [.string(beta.id)], "then the next")
    #expect(try world.fixture.field(second, "next") == .null, "that was the last")
  }

  @Test(arguments: ["", "x", "1", ":a", "x:a"])
  func test_aCursorThatIsNotOne_isRefused(cursor: String) throws {
    let world = try makeWorld()

    let response = world.fixture.call(
      "start.waiting", token: world.starter, ["after": .string(cursor)])

    #expect(response.failure?.code.rawValue == "bad_request", "\(response)")
  }

  @Test func test_aLimitAboveThePageSize_isRefused() throws {
    let world = try makeWorld()

    let response = world.fixture.call(
      "start.waiting", token: world.starter, ["limit": .integer(1000)])

    #expect(response.failure?.code.rawValue == "invalid_page_limit", "\(response)")
  }

  @Test func test_anAnswerNeverExceedsTheFrame() throws {
    let world = try makeWorld()
    for index in 1...40 { try world.waitingAgent("agent \(index)") }
    let set = world.fixture.call(
      "setting.set", token: world.owner,
      ["key": .string("service.frame_max"), "value": .integer(4096)])
    #expect(set.isSuccess, "the smallest frame: \(set)")
    // The frame is read when the service opens its store.
    let small = try ServiceRuntime.open(storeFolder: world.fixture.folder)

    let response = small.dispatcher.handle(
      WireRequest(token: world.starter, operation: "start.waiting", arguments: [:]))

    #expect(try WireCoding.encode(response).count <= 4096, "the answer fits")
    let listed = agents(response).count
    #expect(listed > 0 && listed < 40, "a part of the list: \(listed)")
    var seen = agents(response).compactMap { $0["principal"] }
    var next = try world.fixture.field(response, "next")
    while next != .null, seen.count <= 40 {
      let page = small.dispatcher.handle(
        WireRequest(token: world.starter, operation: "start.waiting", arguments: ["after": next]))
      seen += agents(page).compactMap { $0["principal"] }
      next = try world.fixture.field(page, "next")
    }
    #expect(seen.count == 40, "the cursors lead to every agent: \(seen.count)")
  }
}
