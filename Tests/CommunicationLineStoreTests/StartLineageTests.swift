import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// Two agents that write to each other from their open starts, with every limit but the one under
/// test out of the way. The head writes the first letters.
struct StartLineageTests {
  private let world: StartWorld
  private var fixture: MessagingFixture { world.fixture }

  init() throws {
    world = try StartWorld()
    for key in ["warm.principal", "warm.global", "cold.principal", "cold.global", "pair"] {
      try world.set("limits.starts.\(key)", 1000)
    }
    try world.set("limits.starts.budget.short", 10_000_000)
    try world.set("limits.starts.budget.week", 100_000_000)
    try world.idle(world.fixture.alpha, pid: 100)
    try world.idle(world.fixture.alphaPeer, pid: 101)
  }

  private func admitted(_ agent: Principal) throws -> Bool {
    if case .admitted = try world.reserve(agent) { return true }
    return false
  }

  /// Rounds of: start both who may, let those with an open start write to each other three times
  /// over, end the turns.
  @Test func test_twoAgentsNamedByEachOther_endByDepth() throws {
    try world.set("limits.starts.root", 1000)
    let pair = [fixture.alpha, fixture.alphaPeer]
    let tokens = [fixture.alphaToken, fixture.alphaPeerToken]
    try world.rule(fixture.alpha, by: fixture.alphaPeer)
    try world.rule(fixture.alphaPeer, by: fixture.alpha)
    for index in 0..<2 {
      try world.rule(pair[index], by: fixture.alphaHead)
      try fixture.mail(from: fixture.alphaHeadToken, to: pair[index])
    }

    var starts = 0
    for _ in 0..<50 {
      let woken = try (0..<2).filter { try admitted(pair[$0]) }
      if woken.isEmpty { break }
      starts += woken.count
      for _ in 0..<3 {
        for index in woken { try fixture.mail(from: tokens[index], to: pair[1 - index]) }
      }
      try world.endStarts()
    }

    #expect(starts == 5, "each round is deeper than the one before, until nothing counts")
  }

  @Test func test_anAgentInOneLongStart_getsItsUnnamedCorrespondentStartedByOneRootOnly() throws {
    try world.rule(fixture.alpha, by: fixture.alphaHead)
    try world.rule(fixture.alphaPeer, by: fixture.alpha)
    try fixture.mail(from: fixture.alphaHeadToken, to: fixture.alpha)
    #expect(try admitted(fixture.alpha), "the long turn begins")

    var starts = 0
    for _ in 0..<50 {
      try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)
      guard try admitted(fixture.alphaPeer) else { break }
      starts += 1
      try fixture.mail(from: fixture.alphaPeerToken, to: fixture.alpha)
      try fixture.identity.raw().execute(
        """
        UPDATE starts SET ended_at_ms = 2, outcome = 'turn_ended'
        WHERE agent = '\(fixture.alphaPeer.id.rawValue)' AND ended_at_ms IS NULL
        """)
    }

    #expect(starts == 5, "the root has six starts, and the long turn holds one")
  }
}
