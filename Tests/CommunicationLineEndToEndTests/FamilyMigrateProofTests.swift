import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// `migrate` creates the agents and then proves that each of them can send and receive, with the
/// token files it made, through the running service.
struct FamilyMigrateProofTests {
  private func token(of agent: CreatedAgent) throws -> String {
    try String(contentsOfFile: agent.tokenFile, encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func mode(of path: String) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    return try #require(attributes[.posixPermissions] as? Int)
  }

  /// The activity records of agents, as `operation outcome` lines, every page of them.
  private func agentActivity(_ world: FamilyMigrateWorld) throws -> [String] {
    var lines: [String] = []
    var after: Int64?
    repeat {
      let response = try SocketServiceConnection(socketPath: world.layout.socketURL.path).exchange(
        WireRequest(
          token: world.ownerToken, operation: "activity.list",
          arguments: after.map { ["after": .integer($0)] } ?? [:]))
      guard case .object(let fields)? = response.result,
        case .array(let records)? = fields["records"]
      else { throw ProcessError.didNotStart("activity.list answered: \(response)") }
      for case .object(let entry) in records {
        if case .string(let actor)? = entry["actor"], actor.hasPrefix("principal:"),
          case .string(let operation)? = entry["operation"],
          case .string(let outcome)? = entry["outcome"]
        {
          lines.append("\(operation) \(outcome)")
        }
      }
      if case .integer(let next)? = fields["next"] { after = next } else { after = nil }
    } while after != nil
    return lines
  }

  @Test func test_aFamilyWithADisabledPrincipalOfAnEarlierRun_canBeMigratedAgain() async throws {
    let world = try await FamilyMigrateWorld()
    let earlier = try await world.installed.addAgent(family: "example", name: "example-builder")
    let disabled = try SocketServiceConnection(socketPath: world.layout.socketURL.path).exchange(
      WireRequest(
        token: world.ownerToken, operation: "principal.disable",
        arguments: ["principal": .string(earlier.principalID)]))
    try #require(disabled.failure == nil, "the earlier principal was disabled: \(disabled)")

    let report = try world.migration().migrate(world.plan(), ownerToken: world.ownerToken)

    #expect(report.counts.agentsEnabled == 3, "the three new principals are the enabled ones")
    #expect(report.counts.pendingAtEnd == 0, "nothing is pending for them")
    #expect(
      try world.principals(family: "example").count == 4,
      "the disabled principal of the earlier run is still listed and left alone")
  }

  @Test func test_aMigration_createsEveryAgent_andProvesMailBothWays() async throws {
    let world = try await FamilyMigrateWorld()

    let report = try world.migration().migrate(world.plan(), ownerToken: world.ownerToken)

    #expect(
      report.agents.map(\.name) == ["example-head", "example-builder", "example-reviewer"],
      "the order of the plan")
    #expect(
      report.counts
        == FamilyMigrationCounts(
          agentsPlanned: 3, agentsCreated: 3, agentsEnabled: 3, messagesSent: 3,
          messagesAcknowledged: 3, pendingAtEnd: 0),
      "each agent mails the next, all acknowledged: \(report.counts)")
    let listed = try world.principals(family: "example")
    #expect(listed.count == 3, "exactly the plan's agents")
    #expect(listed.allSatisfy { $0["enabled"] == .bool(true) }, "all enabled")
    #expect(listed.allSatisfy { $0["pending"] == .integer(0) }, "nothing pending")
  }

  @Test func test_theProof_isRealMail_notAFileCheck() async throws {
    let world = try await FamilyMigrateWorld()

    _ = try world.migration().migrate(world.plan(), ownerToken: world.ownerToken)

    let activity = try agentActivity(world)
    #expect(activity.filter { $0 == "send ok" }.count == 3, "three sends reached the service")
    #expect(
      activity.filter { $0 == "acknowledge ok" }.count == 3, "three acknowledgements did too")
  }

  @Test func test_everyFileIsPrivate_theCommandsAreListed_andNoFileHoldsAToken() async throws {
    let world = try await FamilyMigrateWorld()

    let report = try world.migration().migrate(world.plan(), ownerToken: world.ownerToken)

    let listed = try Manifest.read(from: world.layout.manifestURL).files
    let tokens = try report.agents.map(token(of:))
    for agent in report.agents {
      #expect(try mode(of: agent.tokenFile) == 0o600, "\(agent.name): token file mode")
      #expect(try mode(of: agent.instructionFile) == 0o600, "\(agent.name): instructions mode")
      let command = try #require(agent.commandFile, "\(agent.name) has a client")
      #expect(try mode(of: command) == 0o600, "\(agent.name): command file mode")
      #expect(listed.contains(command), "\(agent.name): the command is in the manifest")
      for file in [agent.instructionFile, command] {
        let text = try String(contentsOfFile: file, encoding: .utf8)
        #expect(!tokens.contains { text.contains($0) }, "no token inside \(file)")
      }
    }
  }

  @Test func test_aPlanWithoutAClient_writesNothingUnderTheHome_andPassesTheProof() async throws {
    let world = try await FamilyMigrateWorld()
    let before = world.installed.filesOutsideTheStore()

    let report = try world.migration().migrate(
      world.plan(clients: false), ownerToken: world.ownerToken)

    #expect(world.installed.filesOutsideTheStore() == before, "no file outside the store")
    #expect(report.agents.allSatisfy { $0.commandFile == nil }, "no command file is reported")
    #expect(report.counts.messagesAcknowledged == 3, "and the proof passed")
  }

  @Test func test_anExistingMailCommandFile_meansNoPrincipalIsCreatedAtAll() async throws {
    let world = try await FamilyMigrateWorld()
    let taken = world.commandFile("example-reviewer")
    try FileManager.default.createDirectory(
      at: taken.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "mine".write(to: taken, atomically: true, encoding: .utf8)

    #expect(throws: FamilyMigrationError.self) {
      _ = try world.migration().migrate(world.plan(), ownerToken: world.ownerToken)
    }

    #expect(try world.principals(family: "example").isEmpty, "not even the head was created")
  }

  /// The service refuses the third `send`, the one that closes the ring.
  private func refusingTheThirdSend() -> (any ServiceConnection) -> any ServiceConnection {
    let count = Counter()
    return { inner in
      InterceptingConnection(
        inner,
        replace: { request in
          guard request.operation == "send", count.next() == 3 else { return nil }
          return .failure(code: .internal, message: "refused for the test")
        })
    }
  }

  @Test func test_aFailedProofStep_isNamed_andLeavesThePrincipalsEnabled() async throws {
    let world = try await FamilyMigrateWorld()
    var failure: FamilyMigrationError?

    do {
      _ = try world.migration(wrapping: refusingTheThirdSend()).migrate(
        world.plan(), ownerToken: world.ownerToken)
    } catch let error as FamilyMigrationError {
      failure = error
    }

    guard case .proofFailed(let step, _, let agents, _)? = failure else {
      Issue.record("not a proof failure: \(String(describing: failure))")
      return
    }
    #expect(step == "agents send to the next", "the step is named: \(step)")
    #expect(agents.count == 3, "every agent made is reported")
    #expect(
      try world.principals(family: "example").allSatisfy { $0["enabled"] == .bool(true) },
      "the principals were created correctly and stay as they are")
    let text = "\(String(describing: failure))"
    #expect(try !agents.map(token(of:)).contains { text.contains($0) }, "no token in the error")
    #expect(text.contains(agents[0].principalID), "the principal ids are in the error")
    #expect(text.contains(agents[0].tokenFile), "and the files")
    #expect(
      text.components(separatedBy: "with a read grant on the family").count == 2,
      "and the one agent whose read grant stays: \(text)")
  }

  @Test func test_afterAFailedProof_aSecondRunIsRefusedWhileThePrincipalsAreEnabled() async throws {
    let world = try await FamilyMigrateWorld()
    _ = try? world.migration(wrapping: refusingTheThirdSend()).migrate(
      world.plan(), ownerToken: world.ownerToken)

    do {
      _ = try world.migration().migrate(world.plan(), ownerToken: world.ownerToken)
      Issue.record("the second run was not refused")
    } catch FamilyMigrationError.preflightFailed(let failures) {
      #expect(
        failures.contains { $0.text.contains("enabled principal named example-head") },
        "the enabled principals are named: \(failures)")
      #expect(
        failures.contains { $0.text.contains("revoke its grants and disable it first") },
        "and the way out of an interrupted run: \(failures)")
    }
  }

  /// Changes the files of the agents once the proof has started its first mail round.
  private func tampering(
    _ world: FamilyMigrateWorld, _ change: @escaping @Sendable (_ agents: URL) -> Void
  ) -> (any ServiceConnection) -> any ServiceConnection {
    let once = Once()
    let agents = world.layout.storeFolder.appendingPathComponent("agents", isDirectory: true)
    return { inner in
      InterceptingConnection(
        inner,
        after: { request, _ in
          guard request.operation == "inbox", once.first() else { return }
          change(agents)
        })
    }
  }

  private func files(in folder: URL, ending suffix: String) -> [URL] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    return names.filter { $0.hasSuffix(suffix) }.map { folder.appendingPathComponent($0) }
  }

  private func failedStep(_ run: () async throws -> Void) async -> (
    step: String, reason: String
  )? {
    do {
      try await run()
      Issue.record("the migration did not fail")
    } catch FamilyMigrationError.proofFailed(let step, let reason, _, _) {
      return (step, reason)
    } catch {
      Issue.record("another error: \(error)")
    }
    return nil
  }

  @Test func test_aTokenFileThatIsNotPrivate_failsTheFilesStep() async throws {
    let world = try await FamilyMigrateWorld()
    let loosen = tampering(world) { agents in
      for file in files(in: agents, ending: ".token") {
        chmod(file.path, 0o644)
      }
    }

    let failure = await failedStep {
      _ = try world.migration(wrapping: loosen).migrate(
        world.plan(), ownerToken: world.ownerToken)
    }

    #expect(failure?.step == "files", "the files step is named: \(String(describing: failure))")
    #expect(failure?.reason.contains("mode") == true, "and says it is the mode")
  }

  @Test func test_anInstructionFileThatHoldsAToken_failsTheFilesStep() async throws {
    let world = try await FamilyMigrateWorld()
    let leak = tampering(world) { agents in
      guard let token = files(in: agents, ending: ".token").first,
        let secret = try? String(contentsOf: token, encoding: .utf8)
      else { return }
      for file in files(in: agents, ending: ".md") {
        try? (secret + "\n").write(to: file, atomically: false, encoding: .utf8)
        chmod(file.path, 0o600)
      }
    }

    let failure = await failedStep {
      _ = try world.migration(wrapping: leak).migrate(world.plan(), ownerToken: world.ownerToken)
    }

    #expect(failure?.step == "files", "the files step is named: \(String(describing: failure))")
    #expect(failure?.reason.contains("holds a token") == true, "and says a token is inside")
  }

  @Test func test_anInstructionFileThatHoldsTheOwnerToken_failsTheFilesStep() async throws {
    let world = try await FamilyMigrateWorld()
    let secret = world.ownerToken
    let leak = tampering(world) { agents in
      for file in files(in: agents, ending: ".md") {
        try? (secret + "\n").write(to: file, atomically: false, encoding: .utf8)
        chmod(file.path, 0o600)
      }
    }

    let failure = await failedStep {
      _ = try world.migration(wrapping: leak).migrate(world.plan(), ownerToken: world.ownerToken)
    }

    #expect(failure?.step == "files", "the files step is named: \(String(describing: failure))")
    #expect(failure?.reason.contains("holds a token") == true, "the owner token counts too")
  }

  @Test func test_anotherEnabledPrincipalInTheFamily_failsTheListingStep() async throws {
    let world = try await FamilyMigrateWorld()
    _ = try await world.installed.addAgent(family: "example", name: "someone-else")

    let failure = await failedStep {
      _ = try world.migration().migrate(world.plan(), ownerToken: world.ownerToken)
    }

    #expect(failure?.step == "listing", "the listing step is named: \(String(describing: failure))")
    #expect(failure?.reason.contains("another enabled principal") == true, "and says why")
  }

  @Test func test_mailLeftPendingForANewAgent_failsTheListingStep() async throws {
    let world = try await FamilyMigrateWorld()
    let agents = world.layout.storeFolder.appendingPathComponent("agents", isDirectory: true)
    let socket = world.layout.socketURL.path
    // A message nobody acknowledges: sent from one new agent to another once the proof started.
    let strand = tampering(world) { _ in
      let tokens = files(in: agents, ending: ".token")
      guard tokens.count >= 2,
        let sender = try? String(contentsOf: tokens[0], encoding: .utf8)
          .trimmingCharacters(in: .whitespacesAndNewlines)
      else { return }
      let recipient = tokens[1].deletingPathExtension().lastPathComponent
      _ = try? SocketServiceConnection(socketPath: socket).exchange(
        WireRequest(
          token: sender, operation: "send",
          arguments: [
            "to": .array([.string(recipient)]), "subject": .string("stray"),
            "body": .string("left pending"),
          ]))
    }

    let failure = await failedStep {
      _ = try world.migration(wrapping: strand).migrate(world.plan(), ownerToken: world.ownerToken)
    }

    #expect(failure?.step == "listing", "the listing step is named: \(String(describing: failure))")
    #expect(failure?.reason.contains("still pending") == true, "and says mail is pending")
  }

  @Test func test_aFileThatAppearsAtTheMailCommandOfAnAgentWithoutAClient_failsTheFilesStep()
    async throws
  {
    let world = try await FamilyMigrateWorld()
    let stale = world.commandFile("example-builder")
    let once = Once()
    let appear: (any ServiceConnection) -> any ServiceConnection = { inner in
      InterceptingConnection(
        inner,
        after: { request, _ in
          guard request.operation == "credential.issue", once.first() else { return }
          try? FileManager.default.createDirectory(
            at: stale.deletingLastPathComponent(), withIntermediateDirectories: true)
          try? "late".write(to: stale, atomically: true, encoding: .utf8)
        })
    }

    let failure = await failedStep {
      _ = try world.migration(wrapping: appear).migrate(
        world.plan(clients: false), ownerToken: world.ownerToken)
    }

    #expect(failure?.step == "files", "the files step is named: \(String(describing: failure))")
    #expect(failure?.reason.contains(stale.path) == true, "and the path is in the reason")
  }

  @Test func test_aFailedFilesStep_doesNotClaimThePrincipalsWereCreatedCorrectly() async throws {
    let world = try await FamilyMigrateWorld()
    let loosen = tampering(world) { agents in
      for file in files(in: agents, ending: ".token") { chmod(file.path, 0o644) }
    }
    var text = ""

    do {
      _ = try world.migration(wrapping: loosen).migrate(
        world.plan(), ownerToken: world.ownerToken)
    } catch let error as FamilyMigrationError {
      text = "\(error)"
    }

    #expect(
      text.contains("created and are still enabled"), "it says what is true of every step: \(text)")
    #expect(!text.contains("created correctly"), "it makes no claim about the files")
  }

  @Test func test_anInstructionFileThatCannotBeRead_failsTheFilesStep_withTheReasonFromTheSystem()
    async throws
  {
    let world = try await FamilyMigrateWorld()
    let garble = tampering(world) { agents in
      for file in files(in: agents, ending: ".md") {
        try? Data([0xFF, 0xFE, 0xFD]).write(to: file)
        chmod(file.path, 0o600)
      }
    }

    let failure = await failedStep {
      _ = try world.migration(wrapping: garble).migrate(
        world.plan(), ownerToken: world.ownerToken)
    }

    #expect(failure?.step == "files", "the files step is named: \(String(describing: failure))")
    #expect(
      failure?.reason.contains("cannot be read: ") == true
        && failure?.reason.contains("correct format") == true,
      "the reason of the system is in the text: \(String(describing: failure?.reason))")
  }

  private func ring(of names: [String], _ world: FamilyMigrateWorld) throws -> FamilyPlan {
    let agents = names.map { "{\"name\": \"\($0)\"}" }.joined(separator: ",")
    return try FamilyPlan.parse(
      Data("{\"family\": \"example\", \"agents\": [\(agents)]}".utf8), file: "plan.json")
  }

  @Test(arguments: [["a"], ["a", "b"], ["e", "d", "c", "b", "a"]])
  func test_theProof_isARingInPlanOrder(names: [String]) async throws {
    let world = try await FamilyMigrateWorld()
    let sends = Sends()
    let watch: (any ServiceConnection) -> any ServiceConnection = { inner in
      InterceptingConnection(inner, after: { request, _ in sends.record(request) })
    }

    let report = try world.migration(wrapping: watch).migrate(
      ring(of: names, world), ownerToken: world.ownerToken)

    #expect(report.agents.map(\.name) == names, "the report keeps the order of the plan")
    let ids = report.agents.map(\.principalID)
    #expect(
      sends.recipients == Array(ids.dropFirst()) + ids.prefix(1),
      "each agent mails the next and the last mails the first")
    #expect(report.counts.messagesSent == names.count, "one message per agent")
    #expect(report.counts.messagesAcknowledged == names.count, "each acknowledged")
    #expect(report.counts.pendingAtEnd == 0, "nothing pending")
    #expect(try world.grants().isEmpty, "no grant was asked for")
  }

  @Test func test_readsFamily_isAGrantOfThatAgentOnItsFamily() async throws {
    let world = try await FamilyMigrateWorld()

    let report = try world.migration().migrate(world.plan(), ownerToken: world.ownerToken)

    let grants = try world.grants()
    #expect(grants.count == 1, "one agent of the plan reads its family")
    #expect(grants.first?["reader"] == .string(report.agents[0].principalID), "that agent")
    #expect(grants.first?["reader_kind"] == .string("principal"), "as a principal")
    #expect(grants.first?["target_kind"] == .string("family"), "a family")
    #expect(grants.first?["target"] == .string("example"), "its own")
  }
}

/// The recipient of every `send`, in the order the service received them.
final class Sends: @unchecked Sendable {
  private let lock = NSLock()
  private var seen: [String] = []

  var recipients: [String] { lock.withLock { seen } }

  func record(_ request: WireRequest) {
    guard request.operation == "send", case .array(let to)? = request.arguments["to"],
      case .string(let id)? = to.first
    else { return }
    lock.withLock { seen.append(id) }
  }
}
