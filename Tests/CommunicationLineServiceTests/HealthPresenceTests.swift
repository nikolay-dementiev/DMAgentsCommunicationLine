import CommunicationLineWire
import Foundation
import Testing

/// The health document lists every principal with its presence, read from the same place as
/// `principal.list`, so the two cannot disagree.
@Suite(.timeLimit(.minutes(10))) struct HealthPresenceTests {
  private struct World {
    let fixture: ServiceFixture
    let owner: String
    let alpha: (id: String, token: String)
    let alphaHead: (id: String, token: String)
    let beta: (id: String, token: String)
  }

  private func makeWorld() throws -> World {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()
    let beta = try fixture.enrol(owner: owner, family: "B", name: "beta")
    let alpha = try fixture.enrol(owner: owner, family: "A", name: "alpha")
    let alphaHead = try fixture.enrol(owner: owner, family: "A", name: "alpha head", role: "head")
    return World(fixture: fixture, owner: owner, alpha: alpha, alphaHead: alphaHead, beta: beta)
  }

  private func principals(_ response: WireResponse) throws -> [WireValue] {
    guard case .object(let fields)? = response.result,
      case .array(let items)? = fields["principals"]
    else { throw POSIXError(.EIO) }
    return items
  }

  private func listeningSince(of id: String, in items: [WireValue]) -> WireValue? {
    for item in items {
      if case .object(let entry) = item, entry["id"] == .string(id) {
        return entry["listening_since_ms"]
      }
    }
    return nil
  }

  /// Parks a wait of `token` on a thread of its own; the semaphore is signalled when it ends.
  private func park(_ world: World, token: String) -> DispatchSemaphore {
    let finished = DispatchSemaphore(value: 0)
    let fixture = world.fixture
    Thread.detachNewThread {
      _ = fixture.call("wait", token: token, ["timeout": .integer(900)])
      finished.signal()
    }
    return finished
  }

  /// Returns once `count` waits are parked in the service; a parked wait shows as listening.
  private func waitUntilParked(_ world: World, _ count: Int = 1) async throws {
    nonisolated(unsafe) let runtime = world.fixture.runtime
    let parked = await offPool { runtime.waitForParkedWaits(count, upTo: hangGuard) }
    try #require(parked, "the wait never parked")
  }

  @Test func test_health_listsThePrincipalsExactlyAsPrincipalList() throws {
    let world = try makeWorld()
    _ = world.fixture.call(
      "send", token: world.alphaHead.token,
      ["to": .array([.string(world.alpha.id)]), "subject": .string("s"), "body": .string("b")])
    _ = world.fixture.call(
      "principal.disable", token: world.owner, ["principal": .string(world.beta.id)])

    let health = try principals(world.fixture.call("health", token: world.owner))
    let listing = try principals(world.fixture.call("principal.list", token: world.owner))

    #expect(health == listing, "the same principals, in the same order, with the same fields")
    #expect(health.count == 3, "all three principals are listed")
  }

  @Test func test_health_withAFamily_listsOnlyThatFamily() throws {
    let world = try makeWorld()

    let health = try principals(
      world.fixture.call("health", token: world.owner, ["family": .string("A")]))
    let listing = try principals(
      world.fixture.call("principal.list", token: world.owner, ["family": .string("A")]))

    #expect(health == listing, "the family filter of principal.list")
    #expect(health.count == 2, "the two principals of family A")
  }

  @Test func test_health_showsAParkedWaitAsListening_andEndingItClearsIt() async throws {
    let world = try makeWorld()
    let finished = park(world, token: world.alpha.token)
    try await waitUntilParked(world)

    let items = try principals(world.fixture.call("health", token: world.owner))
    #expect(
      listeningSince(of: world.alpha.id, in: items) == .integer(1_800_000_000_000),
      "the waiting principal is listening since its wait started")
    #expect(
      listeningSince(of: world.beta.id, in: items) == .null, "a principal with no wait is not")

    _ = world.fixture.call(
      "send", token: world.alphaHead.token,
      ["to": .array([.string(world.alpha.id)]), "subject": .string("s"), "body": .string("b")])
    #expect(await signalled(finished), "mail ended the wait")
    let after = try principals(world.fixture.call("health", token: world.owner))
    #expect(
      listeningSince(of: world.alpha.id, in: after) == .null, "an ended wait is not listening")
  }

  @Test func test_health_reportsTheOldestOfTwoWaitsOfOnePrincipal() async throws {
    let world = try makeWorld()
    let first = park(world, token: world.alpha.token)
    try await waitUntilParked(world)
    world.fixture.clock.advance(seconds: 10)
    let second = park(world, token: world.alpha.token)
    try await waitUntilParked(world, 2)

    let items = try principals(world.fixture.call("health", token: world.owner))

    #expect(
      listeningSince(of: world.alpha.id, in: items) == .integer(1_800_000_000_000),
      "listening since the oldest wait, not the newest")
    world.fixture.runtime.cancelWaits()
    #expect(await signalled(first), "the first wait ended")
    #expect(await signalled(second), "the second wait ended")
  }
}
