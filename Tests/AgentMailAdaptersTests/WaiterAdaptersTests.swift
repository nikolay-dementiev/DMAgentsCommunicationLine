import AgentMailCommlineChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

@Suite(.timeLimit(.minutes(10))) struct WaiterAdaptersTests {
  @Test func theWaiterLockAdmitsOneHolderAndIsFreedOnRelease() throws {
    let folder = TemporaryFolder()
    let lock = FlockWaiterLock(path: folder.file("state/waiter.lock"))
    #expect(try lock.isHeld() == false, "nobody holds it at first")
    let first = try lock.acquire()
    #expect(first != nil, "the first waiter gets it")
    #expect(try lock.acquire() == nil, "a second waiter is refused")
    #expect(try lock.isHeld(), "wait --running sees it")
    first?.release()
    #expect(try lock.isHeld() == false, "released")
    #expect(try lock.acquire() != nil, "and can be taken again")
  }

  @Test func theStateStoreRoundTripsAndUsesTheDocumentedShape() throws {
    let folder = TemporaryFolder()
    let store = JSONChannelStateStore(path: folder.file("state/channel-state.json"))
    #expect(try store.health(of: .commline) == nil, "no file means no mark")
    let health = ChannelHealth(
      degradedSinceMs: 5, wakeReported: true, lastProbeMs: 9, reason: "authentication refused")
    try store.set(health, for: .commline)
    #expect(try store.health(of: .commline) == health, "round trip")
    let text = try String(contentsOfFile: folder.file("state/channel-state.json"), encoding: .utf8)
    let object = try #require(
      try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    #expect(object["v"] as? Int == 1, "version 1")
    let commline = ((object["channels"] as? [String: Any])?["commline"]) as? [String: Any]
    #expect(
      Set(commline?.keys.map { $0 } ?? []) == [
        "degraded_since_ms", "wake_reported", "last_probe_ms", "reason",
      ],
      "documented keys: \(commline?.keys.sorted() ?? [])")
    try store.set(nil, for: .commline)
    #expect(try store.health(of: .commline) == nil, "clearing removes the mark")
  }

  @Test func aCorruptStateFileReadsAsNoMarkIsReportedAndCanBeOverwritten() throws {
    let folder = TemporaryFolder()
    folder.write("state/channel-state.json", "{oops")
    let complaints = ComplaintBox()
    let store = JSONChannelStateStore(
      path: folder.file("state/channel-state.json"), complain: { complaints.add($0) })
    #expect(try store.health(of: .commline) == nil, "a damaged file holds no usable mark")
    #expect(
      complaints.all.count == 1 && complaints.all[0].contains("channel-state.json"),
      "the damage is named: \(complaints.all)")
    let health = ChannelHealth(
      degradedSinceMs: 1, wakeReported: true, lastProbeMs: nil, reason: "refused")
    try store.set(health, for: .commline)
    #expect(try store.health(of: .commline) == health, "the file repaired itself")
  }
}

private final class ComplaintBox: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []
  var all: [String] { lock.withLock { lines } }
  func add(_ line: String) { lock.withLock { lines.append(line) } }
}

@Suite(.timeLimit(.minutes(10))) struct WaiterLockRaceTests {
  @Test func aStatusProbeNeverMakesAStartingWaiterBelieveAnotherOneRuns() throws {
    let folder = TemporaryFolder()
    let path = folder.file("state/waiter.lock")
    let probing = FlagBox()
    let prober = Thread {
      let probe = FlockWaiterLock(path: path)
      while !probing.isSet { _ = try? probe.isHeld() }
    }
    prober.start()
    defer { probing.set() }
    var refused = 0
    for _ in 0..<300 {
      let lease = try FlockWaiterLock(path: path).acquire()
      if lease == nil { refused += 1 }
      lease?.release()
    }
    probing.set()
    #expect(refused == 0, "acquire refused \(refused) times although no waiter was running")
  }

  @Test func aChildOfTheWaiterDoesNotKeepTheLockAfterTheWaiterEnds() throws {
    let folder = TemporaryFolder()
    let path = folder.file("state/waiter.lock")
    let lease = try #require(try FlockWaiterLock(path: path).acquire(), "the lock is free")
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = ["5"]
    try child.run()
    defer { child.terminate() }
    lease.release()
    #expect(
      try FlockWaiterLock(path: path).isHeld() == false,
      "the child inherited no descriptor of the lock file")
  }
}

private final class FlagBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false
  var isSet: Bool { lock.withLock { value } }
  func set() { lock.withLock { value = true } }
}

@Suite(.timeLimit(.minutes(10))) struct CommlineWaitTests {
  private struct World {
    let service: CommlineTestService
    let alice: CommlineTestService.Agent
    let bob: CommlineTestService.Agent

    init() async throws {
      service = try await CommlineTestService.start()
      alice = try await service.addAgent(family: "fam", name: "alice")
      bob = try await service.addAgent(family: "fam", name: "bob")
    }

    func channel(_ agent: CommlineTestService.Agent, tokenFile: String? = nil) -> CommlineChannel {
      CommlineChannel(
        config: AgentSettings.CommlineChannel(
          binary: service.commlineBinary, store: service.store, principalID: agent.principalID,
          tokenFile: tokenFile ?? agent.tokenFile),
        peers: [], runner: FoundationProcessRunner(), timeout: .seconds(hangGuard))
    }

    func sendToBob() async throws {
      let bobPeer = Peer(
        name: "bob", role: nil, principalID: bob.principalID, mode: .commline)
      let mail = OutgoingMail(
        mailID: UUID().uuidString.lowercased(), tag: "T", subject: "s", body: "b", route: .commline)
      let delivered = try await channel(alice).deliver(mail, to: bobPeer)
      #expect(delivered == .delivered, "the test mail was sent")
    }
  }

  @Test func pendingMailEndsTheWaitAtOnce() async throws {
    let world = try await World()
    try await world.sendToBob()
    let result = try await world.channel(world.bob).wait(timeout: .seconds(hangGuard))
    #expect(result == .mail, "mail was pending")
  }

  @Test func mailArrivingDuringTheWaitWakesIt() async throws {
    let world = try await World()
    let channel = world.channel(world.bob)
    let waiting = Task { try await channel.wait(timeout: .seconds(hangGuard)) }
    let parked = try await eventually { try await world.service.waitProcessCount() == 1 }
    #expect(parked, "the wait is parked before the mail is sent")
    try await world.sendToBob()
    #expect(try await waiting.value == .mail, "the parked wait ended with mail")
  }

  @Test func noMailEndsInATimeout() async throws {
    let world = try await World()
    #expect(try await world.channel(world.bob).wait(timeout: .seconds(1)) == .timedOut, "exit 9")
  }

  @Test func aStoppedServiceIsUnreachable() async throws {
    let world = try await World()
    await world.service.stop()
    await #expect(throws: WaitFailure.self, "exit 3 is the transient kind") {
      _ = try await world.channel(world.bob).wait(timeout: .seconds(hangGuard))
    }
    do {
      _ = try await world.channel(world.bob).wait(timeout: .seconds(hangGuard))
    } catch let failure as WaitFailure {
      guard case .unreachable = failure else {
        Issue.record("expected unreachable, got \(failure)")
        return
      }
    }
  }

  @Test func aMissingTokenFileIsTerminal() async throws {
    let world = try await World()
    let channel = world.channel(world.bob, tokenFile: world.service.root + "/missing.token")
    do {
      _ = try await channel.wait(timeout: .seconds(hangGuard))
      Issue.record("must fail")
    } catch let failure as WaitFailure {
      guard case .terminal = failure else {
        Issue.record("expected terminal, got \(failure)")
        return
      }
    }
  }

  @Test func cancellingTheCallerLeavesNoWaitProcessBehind() async throws {
    let world = try await World()
    let channel = world.channel(world.bob)
    let waiting = Task { try await channel.wait(timeout: .seconds(3600)) }
    let parked = try await eventually { try await world.service.waitProcessCount() == 1 }
    #expect(parked, "one `commline wait` is parked")
    waiting.cancel()
    let gone = try await eventually { try await world.service.waitProcessCount() == 0 }
    #expect(gone, "the child was stopped with the caller")
    // A call whose child was left running has nothing to report yet: it is not waited for.
    guard gone else { return }
    await #expect(throws: CancellationError.self, "a cancel is reported as a cancel") {
      _ = try await waiting.value
    }
  }
}
