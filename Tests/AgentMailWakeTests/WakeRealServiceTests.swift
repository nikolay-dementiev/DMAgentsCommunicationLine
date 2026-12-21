import AgentMailAdapters
import AgentMailHook
import AgentMailKit
import AgentMailTestSupport
import AgentMailWake
import AgentMailWakeState
import Foundation
import Testing

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private final class Screen: Notifier, @unchecked Sendable {
  private let lock = NSLock()
  private var titles: [String] = []
  var shown: [String] { lock.withLock { titles } }

  func allowedSince(_ date: Date) -> Bool { false }

  func show(_ notice: WakeNotice) async -> NotifyOutcome {
    let title = notice.title
    lock.withLock { titles.append(title) }
    return .shown
  }
}

/// The whole path of a notification with nothing made up: a temporary service, the built
/// `commline`, a real settings file, the list source, the engine, and a spy for the screen.
private final class Stack: @unchecked Sendable {
  let folder = TemporaryFolder()
  let service: CommlineTestService
  let alice: CommlineTestService.Agent
  let bob: CommlineTestService.Agent
  let observer: String
  let screen = Screen()
  let engine: WakeEngine

  init(retired: Bool, includeFamily: Bool = true, observerToken: String? = nil) async throws {
    let started = try await CommlineTestService.start()
    let first = try await started.addAgent(family: "fam", name: "alice")
    let second = try await started.addAgent(family: "fam", name: "bob")
    let token = try await started.issueObserverToken()
    service = started
    alice = first
    bob = second
    observer = observerToken ?? token
    // The master names the family it watches; the principal of the service is in another one.
    let watched = includeFamily ? "fam" : "mine"
    let families: [String: Any] = [watched: ["observer_token_file": observer, "retired": retired]]
    let object: [String: Any] = [
      "version": 1, "families": families,
      "agents": [
        "alice": [
          "family": watched, "mode": "commline", "state_dir": "\(folder.path)/state/alice",
          "commline": [
            "binary": started.commlineBinary, "store": started.store,
            "principal_id": first.principalID, "token_file": first.tokenFile,
          ],
        ]
      ],
    ]
    let master = try MasterFile.parse(try JSONSerialization.data(withJSONObject: object))
    let directory = ProcessCommlineDirectory(
      runner: FoundationProcessRunner(), timeout: .seconds(hangGuard))
    engine = WakeEngine(
      WakeDependencies(
        loadMaster: { master }, loadConfig: { nil },
        makeListSource: { ListSource(master: $0, directory: directory) },
        makeFileSource: { FileSource(master: $0) }, notifier: screen,
        stateStore: WakeStateStore(path: folder.file("w/state.json")),
        heartbeat: HeartbeatFile(path: folder.file("w/heartbeat.json")),
        log: WakeLog(path: folder.file("w/log"))))
  }

  func sendToAlice() async throws {
    let result = try await service.run(
      ["send", "--to", alice.principalID, "--subject", "hello", "--body", "text"], as: bob)
    #expect(result.status == 0, "the mail was sent: \(result.stderr)")
  }

  func drive(_ minutes: Range<Int>) async -> [TickReport] {
    var reports: [TickReport] = []
    for minute in minutes {
      reports.append(await engine.tick(now: start.addingTimeInterval(Double(minute) * 60)))
    }
    return reports
  }
}

struct WakeRealServiceTests {
  @Test func test_aRetiredFamilyWithAnUnreachableAgent_givesOneNotification() async throws {
    let stack = try await Stack(retired: true)
    try await stack.sendToAlice()

    _ = await stack.drive(0..<6)

    #expect(
      stack.screen.shown == ["alice has 1 unhandled mail"], "told once: \(stack.screen.shown)")
  }

  @Test func test_aDisabledPrincipal_givesNone() async throws {
    let stack = try await Stack(retired: false)
    try await stack.sendToAlice()
    try await stack.service.disable(stack.alice)

    _ = await stack.drive(0..<6)

    #expect(stack.screen.shown.isEmpty, "a disabled principal is nobody's: \(stack.screen.shown)")
  }

  @Test func test_aFamilyOutsideTheMaster_givesNone() async throws {
    let stack = try await Stack(retired: false, includeFamily: false)
    try await stack.sendToAlice()

    _ = await stack.drive(0..<6)

    #expect(stack.screen.shown.isEmpty, "nobody watches that family: \(stack.screen.shown)")
  }

  @Test func test_aParkedWait_thatWokenByMail_givesNoneInsideTheLongWait() async throws {
    let stack = try await Stack(retired: false)
    let waiter = Process()
    waiter.executableURL = URL(fileURLWithPath: stack.service.commlineBinary)
    waiter.arguments = [
      "--store", stack.service.store, "--token-file", stack.alice.tokenFile, "wait",
      "--until-mail",
    ]
    try waiter.run()
    defer { waiter.terminate() }
    var parked = false
    let deadline = Date().addingTimeInterval(hangGuard)
    while !parked, Date() < deadline {
      let listing = try await stack.service.run(["principal", "list"])
      parked = listing.stdout.contains("listening since")
      if !parked { _ = await OffPool.blocking { usleep(100_000) } }
    }
    #expect(parked, "the wait is parked in the service")
    let first = await stack.engine.tick(now: start)
    #expect(first.notice == nil, "nothing is pending")

    try await stack.sendToAlice()
    for minute in 1..<8 {
      _ = await stack.engine.tick(now: start.addingTimeInterval(Double(minute) * 60))
    }
    waiter.terminate()
    _ = await OffPool.blocking { waiter.waitUntilExit() }  // the child has ended before the checks

    #expect(stack.screen.shown.isEmpty, "the wake gives the agent time: \(stack.screen.shown)")
  }

  @Test func test_aServiceThatRestarts_doesNotTellTheSameMailAgain() async throws {
    let stack = try await Stack(retired: false)
    try await stack.sendToAlice()
    _ = await stack.drive(0..<4)
    #expect(stack.screen.shown.count == 1, "told: \(stack.screen.shown)")

    try await stack.service.restart()
    _ = await stack.drive(4..<10)

    #expect(stack.screen.shown.count == 1, "once: \(stack.screen.shown)")
  }

  @Test func test_anObserverTokenThatIsRefused_isAFailingSourceAndNotNoMail() async throws {
    let stack = try await Stack(retired: false)
    try await stack.sendToAlice()
    let wrong = stack.folder.file("wrong.token")
    try FileManager.default.copyItem(atPath: stack.alice.tokenFile, toPath: wrong)
    let broken = try await Stack(retired: false, observerToken: wrong)
    try await broken.sendToAlice()

    let reports = await broken.drive(0..<4)

    #expect(
      reports.contains { !$0.problems.isEmpty }, "the refusal is a problem of that source")
    #expect(broken.screen.shown.isEmpty, "and nobody is told on a count nobody could read")
  }
}
