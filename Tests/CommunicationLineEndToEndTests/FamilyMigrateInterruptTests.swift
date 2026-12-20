import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import Darwin
import Foundation
import Testing

/// A run of `family migrate` that a signal stops. Every test sends a real signal to its own
/// process, so each runs in a child of the test run.
@Suite(.timeLimit(.minutes(10))) struct FamilyMigrateInterruptTests {
  @Test(arguments: [SIGINT, SIGTERM, SIGHUP])
  func test_aSignalWhileCreating_undoesTheRun_andLeavesEveryoneElse(signal: Int32) async {
    await #expect(processExitsWith: .success) { [signal = signal as Int32] in
      let world = try await InterruptedWorld()
      defer { world.dispose() }
      let others = try world.unrelatedGrants()

      let run = try await world.migrate(signal, at: [.answer("credential.issue", 2)])

      #expect(run.status == 1, "a failed host command: \(run.err)")
      #expect(run.out.isEmpty, "nothing on standard output: \(run.out)")
      #expect(
        run.err.contains("interrupted by \(InterruptedWorld.name(signal))"),
        "it says what happened: \(run.err)")
      let principals = try world.runPrincipals()
      #expect(principals.count == 2, "nothing was created after the signal")
      #expect(
        principals.allSatisfy { $0["enabled"] == .bool(false) }, "none of them stays enabled")
      let grants = try world.base.grants()
      for grant in grants {
        guard case .integer(let id)? = grant["id"] else {
          Issue.record("a grant has an id")
          continue
        }
        #expect(
          grant["revoked"] == .bool(!others.contains(id)), "only the run's is revoked: \(grant)")
      }
      let own = try #require(try world.runGrantIDs(besides: others).first)
      #expect(run.err.contains("read grant \(own) revoked"), "the grant is named: \(run.err)")
    }
  }

  /// The signal arrives after the last request of the creation: nothing is left to stop but the
  /// run is not finished, so it is undone as a whole.
  @Test func test_aSignalAtTheLastCredential_stillUndoesTheRun() async {
    await #expect(processExitsWith: .success) {
      let world = try await InterruptedWorld()
      defer { world.dispose() }

      let run = try await world.migrate(SIGINT, at: [.answer("credential.issue", 3)])

      #expect(run.status == 1, "\(run.err)")
      let principals = try world.runPrincipals()
      #expect(principals.count == 3, "all were made")
      #expect(principals.allSatisfy { $0["enabled"] == .bool(false) }, "and all are undone")
    }
  }

  @Test func test_aSecondSignalDuringTheRollback_doesNotStopIt() async {
    await #expect(processExitsWith: .success) {
      let world = try await InterruptedWorld()
      defer { world.dispose() }

      let run = try await world.migrate(
        SIGTERM, at: [.answer("credential.issue", 2), .answer("grant.revoke", 1)])

      #expect(run.status == 1, "\(run.err)")
      #expect(
        try world.runPrincipals().allSatisfy { $0["enabled"] == .bool(false) },
        "the rollback went on")
      #expect(
        try world.base.grants().allSatisfy { $0["revoked"] == .bool(true) },
        "and the grant is revoked")
    }
  }

  @Test func test_aSignalDuringThePreflight_createsNothing() async {
    await #expect(processExitsWith: .success) {
      let world = try await InterruptedWorld()
      defer { world.dispose() }

      let run = try await world.migrate(SIGHUP, at: [.answer("whoami", 1)])

      #expect(run.status == 1, "\(run.err)")
      #expect(run.err.contains("interrupted by SIGHUP"), "\(run.err)")
      #expect(try world.base.principals(family: "example").isEmpty, "nothing was created")
    }
  }

  /// A proof that does not finish leaves the principals as they are, as a failed one does.
  @Test func test_aSignalDuringTheProof_keepsThePrincipals_andNamesTheStepAndTheGrant() async {
    await #expect(processExitsWith: .success) {
      let world = try await InterruptedWorld()
      defer { world.dispose() }

      let run = try await world.migrate(SIGINT, at: [.answer("send", 1)], json: true)

      #expect(run.status == 1, "\(run.err)")
      let principals = try world.runPrincipals()
      #expect(principals.count == 3, "all were made")
      #expect(principals.allSatisfy { $0["enabled"] == .bool(true) }, "and all stay")
      let error = try InterruptedWorld.error(in: run.err)
      guard case .string(let message)? = error["message"] else {
        Issue.record("an error has a message")
        return
      }
      #expect(
        message.contains("agents send to the next") && message.contains("interrupted by SIGINT"),
        "the step and the reason: \(message)")
      let grant = try #require(try world.base.grants().first)
      #expect(grant["revoked"] == .bool(false), "the grant stays")
      #expect(error["grants"] == InterruptedWorld.report(of: grant), "and is named: \(error)")
    }
  }

  @Test func test_theJSONErrorOfAnInterruptedRun_namesEveryGrantAndWhatBecameOfIt() async {
    await #expect(processExitsWith: .success) {
      let world = try await InterruptedWorld()
      defer { world.dispose() }

      let run = try await world.migrate(SIGINT, at: [.answer("credential.issue", 2)], json: true)

      let error = try InterruptedWorld.error(in: run.err)
      let grant = try #require(try world.base.grants().first)
      #expect(error["code"] == .string("host_command_failed"), "an existing code: \(error)")
      #expect(error["grants"] == InterruptedWorld.report(of: grant), "\(error)")
    }
  }

  /// `nohup` and a background job of a script start a program with a signal ignored: that signal
  /// asks for nothing.
  @Test func test_aSignalTheCallerHadIgnored_doesNotStopTheRun() async {
    await #expect(processExitsWith: .success) {
      _ = Darwin.signal(SIGHUP, SIG_IGN)
      let world = try await InterruptedWorld()
      defer { world.dispose() }

      let run = try await world.migrate(SIGHUP, at: [.answer("credential.issue", 2)])

      #expect(run.status == 0, "the run finishes: \(run.err)")
      #expect(
        try world.runPrincipals().map { $0["enabled"] } == Array(repeating: .bool(true), count: 3),
        "and keeps what it made")
    }
  }

  /// A dry run creates nothing, so it keeps the default of every signal.
  @Test func test_aSignalDuringADryRun_endsTheProcess() async {
    await #expect(processExitsWith: .signal(SIGINT)) {
      let world = try await InterruptedWorld()
      defer { world.dispose() }

      _ = try await world.migrate(SIGINT, at: [.answer("whoami", 1)], dryRun: true)
    }
  }
}

/// The signal is raised when the service has answered the `count`th request of an operation: the
/// run has sent nothing else yet.
private struct SignalPoint: Sendable {
  let operation: String
  let count: Int

  static func answer(_ operation: String, _ count: Int) -> SignalPoint {
    SignalPoint(operation: operation, count: count)
  }
}

/// An installed commline with the command line of this process on it, as `commline` wires it.
private final class InterruptedWorld: @unchecked Sendable {
  let base: FamilyMigrateWorld

  init() async throws { base = try await FamilyMigrateWorld() }

  /// A test of this suite runs in a process of its own that ends without releasing anything, so the
  /// service and the home are ended here and not left to a `deinit`.
  func dispose() {
    do { try base.installed.dispose() } catch {
      Issue.record(error, "the test home was not removed")
    }
  }

  static func name(_ signal: Int32) -> String {
    [SIGINT: "SIGINT", SIGTERM: "SIGTERM", SIGHUP: "SIGHUP"][signal] ?? "?"
  }

  static func error(in text: String) throws -> [String: WireValue] {
    let document = try JSONDecoder().decode(WireValue.self, from: Data(text.utf8))
    guard case .object(let fields) = document, case .object(let error)? = fields["error"] else {
      throw ProcessError.didNotStart("not an error document: \(text)")
    }
    return error
  }

  /// The `grants` field of an error document for one grant, as `grant.list` shows it now.
  static func report(of grant: [String: WireValue]) -> WireValue {
    .array([
      .object([
        "id": grant["id"] ?? .null, "principal_id": grant["reader"] ?? .null,
        "revoked": grant["revoked"] ?? .null,
      ])
    ])
  }

  func migrate(
    _ number: Int32, at points: [SignalPoint], json: Bool = false, dryRun: Bool = false
  ) async throws -> (status: Int32, out: String, err: String) {
    let plan = base.installed.home.url.appendingPathComponent("plan.json")
    try Data(
      """
      {"family": "example", "agents": [
        {"name": "example-head", "reads_family": true},
        {"name": "example-builder"}, {"name": "example-reviewer"}]}
      """.utf8
    ).write(to: plan)
    let launchd = base.installed.launchd
    let installed = base.installed
    let counters = Dictionary(uniqueKeysWithValues: points.map { ($0.operation, Counter()) })
    let raise: @Sendable (WireRequest, WireResponse) -> Void = { request, _ in
      guard let count = counters[request.operation]?.next() else { return }
      if points.contains(where: { $0.operation == request.operation && $0.count == count }) {
        // A dry run keeps the default of the signal, so this process ends here with no chance to
        // stop the service it started: the service is stopped first.
        if dryRun {
          do { try launchd.bootout(label: HostLayout.launchAgentLabel, userID: 501) } catch {
            Issue.record(error, "the service was not stopped")
          }
          // The signal ends this process, so nothing after it could remove the home.
          do { try installed.dispose() } catch {
            Issue.record(error, "the test home was not removed")
          }
        }
        _ = kill(getpid(), number)
      }
    }
    let layout = base.layout
    var arguments = [
      "family", "migrate", "--plan", plan.path, "--home", base.installed.home.url.path,
      "--store", layout.storeFolder.path, "--token-file", layout.ownerTokenURL.path,
    ]
    if json { arguments.append("--json") }
    if dryRun { arguments.append("--dry-run") }
    let command = arguments
    return await offPool {
      let out = Lines()
      let err = Lines()
      let runner = CommandRunner(
        connect: { SocketServiceConnection(socketPath: $0) },
        tokenReader: TokenReader(standardInput: { nil }),
        standardOutput: { out.add($0) }, standardError: { err.add($0) },
        host: SystemHostCommands(
          executableFolder: layout.clientBinary.deletingLastPathComponent(),
          defaultHome: layout.home, launchd: launchd,
          connect: {
            InterceptingConnection(SocketServiceConnection(socketPath: $0), after: raise)
          }))
      let status = runner.run(command)
      return (status, out.text, err.text)
    }
  }

  private func ask(_ operation: String, _ arguments: [String: WireValue]) throws
    -> [String: WireValue]
  {
    let response = try SocketServiceConnection(socketPath: base.layout.socketURL.path).exchange(
      WireRequest(token: base.ownerToken, operation: operation, arguments: arguments))
    guard case .object(let fields)? = response.result else {
      throw ProcessError.didNotStart("\(operation) answered: \(response)")
    }
    return fields
  }

  /// Two live grants the run has nothing to do with: one in its own family and one on another.
  func unrelatedGrants() throws -> [Int64] {
    let neighbour = try ask(
      "principal.create", ["family": .string("example"), "name": .string("example-old")])
    let outsider = try ask(
      "principal.create", ["family": .string("other"), "name": .string("other-old")])
    return try [(neighbour, "example"), (outsider, "other")].map { principal, family in
      let made = try ask(
        "grant.add",
        [
          "reader_kind": .string("principal"), "reader": try #require(principal["id"]),
          "target_kind": .string("family"), "target": .string(family),
        ])
      guard case .integer(let id)? = made["id"] else {
        throw ProcessError.didNotStart("grant.add answered without an id")
      }
      return id
    }
  }

  /// The principals the run made: those of the plan's family but the neighbour.
  func runPrincipals() throws -> [[String: WireValue]] {
    try base.principals(family: "example").filter { $0["name"] != .string("example-old") }
  }

  func runGrantIDs(besides others: [Int64]) throws -> [Int64] {
    try base.grants().compactMap { grant in
      guard case .integer(let id)? = grant["id"], !others.contains(id) else { return nil }
      return id
    }
  }
}

private final class Lines: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []

  var text: String { lock.withLock { lines.joined(separator: "\n") } }

  func add(_ line: String) { lock.withLock { lines.append(line) } }
}
