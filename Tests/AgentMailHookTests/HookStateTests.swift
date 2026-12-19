import AgentMailHook
import AgentMailTestSupport
import Foundation
import Testing

private final class Clock: @unchecked Sendable {
  private let lock = NSLock()
  private var time = Date(timeIntervalSince1970: 1_800_000_000)
  var now: Date { lock.withLock { time } }
  func advance(_ seconds: TimeInterval) { lock.withLock { time += seconds } }
}

struct HookStateTests {
  private let folder = TemporaryFolder()
  private let clock = Clock()

  private var hook: String { folder.file("state/hook") }

  private func store(client: ClientKind = .claudeCode) -> HookStateStore {
    HookStateStore(stateDir: folder.file("state"), client: client, now: { [clock] in clock.now }) {
      _ in
    }
  }

  private func claim(_ keys: [String], session: String = "s1", binding: String = "a") throws
    -> HookStateStore.Claim
  {
    try store().claim(session: session, binding: binding, keys: keys)
  }

  private func mode(_ path: String) -> mode_t {
    var info = stat()
    return lstat(path, &info) == 0 ? info.st_mode & 0o7777 : 0
  }

  private func files() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: hook).sorted()
  }

  @Test func test_claim_overAStateOfAnotherVersion_refuses() throws {
    _ = try claim(["m1"])
    folder.write("state/hook/agent.json", "{\"version\":2,\"blocks\":[]}")

    #expect(throws: (any Error).self) { try claim(["m2"]) }
  }

  @Test func test_claim_blocksOnceForTheSameItems() throws {
    #expect(try claim(["m1", "m2"]) == .block, "new mail")
    #expect(try claim(["m1", "m2"]) == .nothingNew, "the same again")
    #expect(try claim(["m2"]) == .nothingNew, "one of two acknowledged")
    #expect(try claim(["m2", "m3"]) == .block, "something new")
  }

  @Test func test_claim_ofNoItems_isNothingNew() throws {
    #expect(try claim([]) == .nothingNew, "nothing waits")
  }

  @Test func test_claim_isPerSessionAndPerBinding() throws {
    _ = try claim(["m1"])

    #expect(try claim(["m1"], session: "s2") == .block, "another session")
    #expect(try claim(["m1"], binding: "b") == .block, "the folder was bound anew")
  }

  @Test func test_claim_stopsAtTheHourlyCeilingOfAllSessions() throws {
    for index in 0..<HookLimits.blocksPerHour {
      #expect(try claim(["m\(index)"], session: "s\(index)") == .block, "\(index)")
    }

    #expect(try claim(["x"], session: "other") == .ceiling, "the agent's ceiling")
    clock.advance(3601)
    #expect(try claim(["x"], session: "other") == .block, "an hour later, still unannounced")
  }

  @Test func test_claim_stopsAtTheDailyCeiling() throws {
    var blocked = 0
    for index in 0..<40 {
      if try claim(["m\(index)"]) == .block { blocked += 1 }
      clock.advance(1000)
    }

    #expect(blocked == HookLimits.blocksPerDay, "\(blocked)")
  }

  @Test func test_stateFiles_arePrivate_andHoldNoNames() throws {
    _ = try claim(["SENTINEL-sender"], session: "SENTINEL-session", binding: "SENTINEL-binding")

    #expect(mode(hook) == 0o700, "folder")
    for name in try files() {
      #expect(mode("\(hook)/\(name)") == 0o600, "\(name)")
      #expect(!name.contains("SENTINEL"), "\(name)")
      #expect(folder.read("state/hook/\(name)")?.contains("SENTINEL") == false, "\(name)")
    }
  }

  @Test func test_brokenState_isSetAside_andDoesNotBlock() throws {
    _ = try claim(["m1"])
    let session = try #require(try files().first { $0.hasPrefix("claude-code-") })
    folder.write("state/hook/\(session)", "{not json")

    #expect(throws: (any Error).self) { try claim(["m2"]) }
    #expect(folder.exists("state/hook/\(session).broken"), "kept for a look")
  }

  @Test func test_brokenCeiling_doesNotBlock() throws {
    _ = try claim(["m1"])
    folder.write("state/hook/agent.json", "[]")

    #expect(throws: (any Error).self) { try claim(["m2"]) }
  }

  @Test(arguments: [0o500, 0o770])
  func test_aFolderThatCannotBeTrusted_doesNotBlock(permissions: Int) throws {
    _ = try claim(["m1"])
    try FileManager.default.setAttributes(
      [.posixPermissions: permissions], ofItemAtPath: hook)

    #expect(throws: (any Error).self) { try claim(["m2"]) }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook)
  }

  @Test func test_twoClaimsAtOnce_blockOnce() async throws {
    let results = try await withThrowingTaskGroup(of: HookStateStore.Claim.self) { group in
      for _ in 0..<8 { group.addTask { try claim(["m1"]) } }
      return try await group.reduce(into: []) { $0.append($1) }
    }

    #expect(results.filter { $0 == .block }.count == 1, "\(results)")
  }

  @Test func test_claim_removesStateOfSessionsLongGone() throws {
    _ = try claim(["m1"], session: "old")
    let old = try #require(try files().first { $0.hasPrefix("claude-code-") })
    try FileManager.default.setAttributes(
      [.modificationDate: clock.now - HookLimits.stateRetention - 60],
      ofItemAtPath: "\(hook)/\(old)")

    _ = try claim(["m2"], session: "new")

    #expect(!folder.exists("state/hook/\(old)"), "removed")
    #expect(try files().filter { $0.hasPrefix("claude-code-") }.count == 1, "the new one stays")
  }

  @Test func test_preview_answersAsClaimWould_andWritesNothing() throws {
    let store = store()
    let first = try store.preview(session: "s1", binding: "a", keys: ["k"])
    let again = try store.preview(session: "s1", binding: "a", keys: ["k"])
    let written = (try? files()) ?? []
    let claimed = try store.claim(session: "s1", binding: "a", keys: ["k"])
    let known = try store.preview(session: "s1", binding: "a", keys: ["k"])

    #expect(first == .block && again == .block, "asking twice does not use up the turn")
    #expect(written.allSatisfy { $0 == "lock" }, "nothing but the lock is written: \(written)")
    #expect(claimed == .block, "the claim after it still blocks")
    #expect(known == .nothingNew, "once announced, the preview says so too")
  }

  @Test func test_preview_atTheCeiling_saysCeiling_withoutCountingATurn() throws {
    let store = store()
    for index in 0..<HookLimits.blocksPerHour {
      _ = try store.claim(session: "s\(index)", binding: "a", keys: ["k\(index)"])
    }

    let answer = try store.preview(session: "new", binding: "a", keys: ["fresh"])

    #expect(answer == .ceiling, "the same rule as the claim")
  }
}
