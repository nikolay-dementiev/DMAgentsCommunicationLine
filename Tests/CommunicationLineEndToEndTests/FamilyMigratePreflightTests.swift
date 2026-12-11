import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// Every check that can run before the first principal exists runs first: a plan that cannot
/// finish creates nothing.
struct FamilyMigratePreflightTests {
  /// What the preflight reported, or a recorded issue when it passed or failed another way.
  private func failures(_ work: () throws -> Void) -> [String] {
    do {
      try work()
      Issue.record("the checks passed")
    } catch FamilyMigrationError.preflightFailed(let failures) {
      return failures.map(\.text)
    } catch {
      Issue.record("another error: \(error)")
    }
    return []
  }

  private func occupy(_ file: URL, with text: String = "mine") throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: file, atomically: true, encoding: .utf8)
  }

  @Test func test_anExistingMailCommandFile_failsTheChecks_andNoPrincipalIsCreated() async throws {
    let world = try await FamilyMigrateWorld.make()
    let taken = world.commandFile("example-reviewer")
    try occupy(taken)

    let reported = failures {
      try world.migration().preflight(world.plan(), ownerToken: world.ownerToken)
    }

    #expect(reported.contains { $0.contains(taken.path) }, "the file is named: \(reported)")
    #expect(try world.principals(family: "example").isEmpty, "no principal exists, not even off")
    #expect(try String(contentsOf: taken, encoding: .utf8) == "mine", "the file is untouched")
  }

  @Test func test_everyFailedCheckIsReported_notOnlyTheFirst() async throws {
    let world = try await FamilyMigrateWorld.make()
    let bare = ShortFolder()
    try FileManager.default.createDirectory(at: bare.url, withIntermediateDirectories: true)
    let layout = HostLayout(home: bare.url)

    let reported = failures {
      try world.migration(on: layout).preflight(world.plan(), ownerToken: world.ownerToken)
    }

    #expect(
      reported.contains { $0.contains("not installed") && $0.contains(layout.manifestURL.path) },
      "no manifest is reported: \(reported)")
    #expect(reported.contains { $0.contains("not reachable") }, "no service is reported")
  }

  @Test func test_anOwnerTokenTheServiceRefuses_failsTheChecks() async throws {
    let world = try await FamilyMigrateWorld.make()

    let reported = failures {
      try world.migration().preflight(world.plan(), ownerToken: "not-a-token")
    }

    #expect(reported.contains { $0.contains("owner token") }, "the token is named: \(reported)")
    #expect(try world.principals(family: "example").isEmpty, "nothing was created")
  }

  @Test func test_anObserverToken_failsTheChecks_becauseItCanListPrincipalsButIsNotTheOwner()
    async throws
  {
    let world = try await FamilyMigrateWorld.make()
    let issued = try SocketServiceConnection(socketPath: world.layout.socketURL.path).exchange(
      WireRequest(token: world.ownerToken, operation: "observer.issue", arguments: [:]))
    guard case .object(let fields)? = issued.result, case .string(let observer)? = fields["token"]
    else { throw ProcessError.didNotStart("observer.issue answered: \(issued)") }

    let reported = failures {
      try world.migration().preflight(world.plan(), ownerToken: observer)
    }

    #expect(
      reported.contains { $0.contains("owner token") }, "the owner token is named: \(reported)")
    #expect(try world.principals(family: "example").isEmpty, "nothing was created")
  }

  @Test func test_anEnabledPrincipalOfTheSameName_blocks_aDisabledOneDoesNot() async throws {
    let world = try await FamilyMigrateWorld.make()
    let existing = try await world.installed.addAgent(family: "example", name: "example-builder")

    let reported = failures {
      try world.migration().preflight(world.plan(), ownerToken: world.ownerToken)
    }
    #expect(
      reported.contains { $0.contains("example-builder") && $0.contains("already exists") },
      "the enabled principal is named: \(reported)")

    let disabled = try SocketServiceConnection(socketPath: world.layout.socketURL.path).exchange(
      WireRequest(
        token: world.ownerToken, operation: "principal.disable",
        arguments: ["principal": .string(existing.principalID)]))
    #expect(disabled.isSuccess, "the owner disables it")
    try world.migration().preflight(world.plan(), ownerToken: world.ownerToken)
  }

  @Test func test_aFileAtTheMailCommandOfAnAgentWithoutAClient_failsTheChecks_andNothingIsCreated()
    async throws
  {
    let world = try await FamilyMigrateWorld.make()
    let stale = world.commandFile("example-builder")
    try occupy(stale)

    let reported = failures {
      _ = try world.migration().migrate(world.plan(clients: false), ownerToken: world.ownerToken)
    }

    #expect(
      reported.contains { $0.contains(stale.path) && $0.contains("example-builder") },
      "the file and the agent are named: \(reported)")
    #expect(try world.principals(family: "example").isEmpty, "no principal was created")
    #expect(try String(contentsOf: stale, encoding: .utf8) == "mine", "the file is untouched")
  }

  @Test func test_aDryRun_saysWhatItWouldCreate_andCreatesNothing() async throws {
    let world = try await FamilyMigrateWorld.make()
    let before = world.installed.filesOutsideTheStore()

    let lines = try world.migration().dryRun(world.plan(), ownerToken: world.ownerToken)

    let text = lines.joined(separator: "\n")
    for name in ["example-head", "example-builder", "example-reviewer"] {
      #expect(text.contains(name), "\(name) is listed")
      #expect(
        text.contains(world.commandFile(name).path), "its mail command file is listed: \(text)")
    }
    #expect(try world.principals(family: "example").isEmpty, "no principal was created")
    #expect(world.installed.filesOutsideTheStore() == before, "no file was written")
  }

  @Test func test_aDryRunWithoutClients_listsNoMailCommandFile() async throws {
    let world = try await FamilyMigrateWorld.make()

    let lines = try world.migration().dryRun(
      world.plan(clients: false), ownerToken: world.ownerToken)

    #expect(
      !lines.joined(separator: "\n").contains(world.layout.claudeCommandsFolder.path),
      "no agent has a client, so no command file is named")
  }

  @Test func test_aDryRun_runsTheChecksToo() async throws {
    let world = try await FamilyMigrateWorld.make()
    try occupy(world.commandFile("example-head"))

    let reported = failures {
      _ = try world.migration().dryRun(world.plan(), ownerToken: world.ownerToken)
    }

    #expect(!reported.isEmpty, "a dry run that would fail says so")
  }
}
