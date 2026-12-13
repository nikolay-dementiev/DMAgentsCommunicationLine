import Foundation
import Testing

/// `commline family migrate` through the installed `commline` binary: what it prints, what it
/// leaves behind and the status it exits with.
struct FamilyMigrateCommandEndToEndTests {
  private static let planJSON = """
    {"family": "example", "agents": [
      {"role": "head", "name": "example-head", "client": "claude-code", "reads_family": true},
      {"role": "agent", "name": "example-builder", "client": "claude-code"},
      {"role": "agent", "name": "example-reviewer"}]}
    """

  private func writePlan(
    _ text: String = planJSON, named name: String = "plan.json", in world: FamilyMigrateWorld
  ) throws -> String {
    let file = world.installed.home.url.appendingPathComponent(name)
    try text.write(to: file, atomically: true, encoding: .utf8)
    return file.path
  }

  private func migrate(
    _ world: FamilyMigrateWorld, plan: String, extra: [String] = []
  ) async throws -> (status: Int32, out: String, err: String) {
    try await world.installed.run(
      ["family", "migrate", "--plan", plan, "--home", world.installed.home.url.path] + extra,
      tokenFile: world.layout.ownerTokenURL.path)
  }

  @Test func test_theJSONReport_isOneObject_withTheFieldsOfTheContract() async throws {
    let world = try await FamilyMigrateWorld()
    let plan = try writePlan(in: world)

    let result = try await migrate(world, plan: plan, extra: ["--json"])

    #expect(result.status == 0, "a migration that proves its mail exits 0: \(result.err)")
    let report = try #require(
      try JSONSerialization.jsonObject(with: Data(result.out.utf8)) as? [String: Any],
      "standard output is one JSON object: \(result.out)")
    #expect(report["version"] as? Int == 1, "the report carries its version")
    #expect(report["family"] as? String == "example", "the family")
    let agents = try #require(report["agents"] as? [[String: Any]], "the agents, as a list")
    #expect(
      agents.map { $0["name"] as? String }
        == ["example-head", "example-builder", "example-reviewer"],
      "the order of the plan")
    #expect(agents.map { $0["role"] as? String } == ["head", "agent", "agent"], "their roles")
    for agent in agents {
      for key in ["principal_id", "token_file", "instruction_file"] {
        #expect(agent[key] is String, "\(agent["name"] ?? "?") has \(key)")
      }
    }
    #expect(
      agents.map { $0["command_file"] is String } == [true, true, false],
      "a command file only for an agent with a client, null for the others")
    let counts = try #require(report["counts"] as? [String: Int], "the counts")
    #expect(counts["agents_planned"] == 3, "planned")
    #expect(counts["agents_created"] == 3, "created")
    #expect(counts["agents_enabled"] == 3, "enabled")
    #expect(counts["pending_at_end"] == 0, "nothing is left pending")
    #expect(
      (counts["messages_sent"] ?? 0) > 0
        && counts["messages_sent"] == counts["messages_acknowledged"],
      "every proof message was sent and acknowledged")
    #expect(try world.principals(family: "example").count == 3, "the service lists the family")
  }

  @Test func test_aDryRun_listsWhatItWouldCreate_andCreatesNothing() async throws {
    let world = try await FamilyMigrateWorld()
    let plan = try writePlan(in: world)

    let result = try await migrate(world, plan: plan, extra: ["--dry-run"])

    #expect(result.status == 0, "a dry run that finds no fault exits 0: \(result.err)")
    for name in ["example-head", "example-builder", "example-reviewer"] {
      #expect(result.out.contains(name), "the dry run names \(name)")
    }
    #expect(try world.principals(family: "example").isEmpty, "no principal was created")
    #expect(
      !FileManager.default.fileExists(atPath: world.commandFile("example-head").path),
      "no command file was written")
  }

  @Test func test_aPlanThatIsRefused_exitsWithTheUsageStatus_namingTheFileAndTheField() async throws
  {
    let world = try await FamilyMigrateWorld()
    let plan = try writePlan(
      """
      {"family": "example", "agents": [
        {"role": "head", "name": "example-head", "reads_family": true},
        {"role": "agent", "name": ""}]}
      """, in: world)

    let result = try await migrate(world, plan: plan)

    #expect(result.status == 2, "a plan problem is a usage error")
    #expect(result.out.isEmpty, "nothing is printed as a result: \(result.out)")
    #expect(
      result.err.contains(plan) && result.err.contains("agents[1].name"),
      "stderr names the file and the field: \(result.err)")
    #expect(try world.principals(family: "example").isEmpty, "nothing was created")
  }

  /// The plan is checked as a whole before anything is created: a refused character in the last
  /// agent leaves no principal and no grant of the first.
  @Test(arguments: ["a@b", "$ARGUMENTS"])
  func test_aPlanWithARefusedCharacter_createsNothing(name: String) async throws {
    let world = try await FamilyMigrateWorld()
    let plan = try writePlan(
      """
      {"family": "example", "agents": [
        {"name": "example-head", "reads_family": true},
        {"name": "\(name)"}]}
      """, in: world)

    let result = try await migrate(world, plan: plan)

    #expect(result.status == 2, "a plan problem is a usage error: \(result.err)")
    #expect(result.err.contains("agents[1].name"), "stderr names the field: \(result.err)")
    #expect(try world.principals(family: "example").isEmpty, "nothing was created")
  }

  @Test func test_aNameWithASpaceAtTheEnd_isRefused_notCreatedAsASecondEnabledPrincipal()
    async throws
  {
    let world = try await FamilyMigrateWorld()
    _ = try await world.installed.addAgent(family: "example", name: "example-head")
    let plan = try writePlan(
      """
      {"family": "example", "agents": [
        {"role": "head", "name": "example-head ", "reads_family": true},
        {"role": "agent", "name": "example-builder"}]}
      """, in: world)

    let result = try await migrate(world, plan: plan)

    #expect(result.status == 2, "a name the service would trim is a plan problem: \(result.err)")
    #expect(result.err.contains("agents[0].name"), "stderr names the field: \(result.err)")
    #expect(
      try world.principals(family: "example").count == 1,
      "the enabled principal is still the only one of the family")
  }

  @Test func test_aCommandFileThatExists_failsThePreflight_andNothingIsCreated() async throws {
    let world = try await FamilyMigrateWorld()
    let plan = try writePlan(in: world)
    let taken = world.commandFile("example-builder")
    try FileManager.default.createDirectory(
      at: taken.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "not ours".write(to: taken, atomically: true, encoding: .utf8)

    let result = try await migrate(world, plan: plan)

    #expect(result.status == 1, "a preflight failure exits 1")
    #expect(result.out.isEmpty, "standard output stays empty: \(result.out)")
    #expect(result.err.contains(taken.path), "stderr names the file in the way: \(result.err)")
    #expect(try world.principals(family: "example").isEmpty, "nothing was created")
    #expect(
      try String(contentsOf: taken, encoding: .utf8) == "not ours", "the file was left as it was")
  }

  @Test func test_standardError_neverHoldsATokenOfTheOwnerOrOfTheNewAgents() async throws {
    let world = try await FamilyMigrateWorld()
    let broken = try writePlan("{", named: "broken.json", in: world)
    let plan = try writePlan(in: world)

    let failed = try await migrate(world, plan: broken)
    let done = try await migrate(world, plan: plan)

    var secrets = [world.ownerToken]
    let tokenFiles = try FileManager.default.subpathsOfDirectory(
      atPath: world.layout.storeFolder.path
    ).filter { $0.hasSuffix(".token") }
    for file in tokenFiles {
      let text = try String(
        contentsOf: world.layout.storeFolder.appendingPathComponent(file), encoding: .utf8
      ).trimmingCharacters(in: .newlines)
      if !text.isEmpty { secrets.append(text) }
    }
    #expect(done.status == 0, "the migration itself finished: \(done.err)")
    #expect(secrets.count > 3, "the new agents have token files to look for")
    for secret in secrets {
      #expect(!failed.err.contains(secret), "a refused plan prints no token")
      #expect(!done.err.contains(secret), "a finished migration prints no token on stderr")
      #expect(!done.out.contains(secret), "nor on standard output")
    }
  }
}
