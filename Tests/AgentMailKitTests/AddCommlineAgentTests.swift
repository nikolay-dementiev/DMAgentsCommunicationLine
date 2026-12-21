import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

/// `mail-settings add-agent` for an agent on commline. The principal and its token file are made
/// by the owner; the kit only records them after it has looked.
@Suite struct AddCommlineAgentTests {
  private func world(principal: PrincipalInfo? = nil) throws -> ToolWorld {
    let world = try ToolWorld()
    world.folder.write("tokens/pid-carol.token", "secret", mode: 0o600)
    world.directory.principals.append(principal ?? Self.carol())
    return world
  }

  private static func carol(enabled: Bool = true) -> PrincipalInfo {
    PrincipalInfo(
      id: "pid-carol", family: "fam", role: "agent", name: "carol", enabled: enabled, pending: 0,
      listeningSinceMs: nil)
  }

  private func arguments(
    _ world: ToolWorld, family: String = "fam", principal: String = "pid-carol"
  ) -> [String] {
    [
      "add-agent", "carol", "--family", family, "--principal", principal, "--token-file",
      "\(world.root)/tokens/pid-carol.token", "--binary", "/usr/bin/true", "--store",
      "\(world.root)/store", "--state-dir", "\(world.root)/state/carol",
    ]
  }

  private func run(_ world: ToolWorld, _ arguments: [String]) async -> KitResult {
    await world.run(.settings, arguments, terminal: ScriptedTerminal(answers: ["y"]))
  }

  @Test func theAgentIsRecordedAfterCommlineKnowsIt() async throws {
    let world = try world()

    let result = await run(world, arguments(world))

    #expect(result.status == 0, "added: \(result.stderr)")
    let agent = try #require(try MasterFile.parse(world.masterBytes).agents["carol"], "carol")
    #expect(agent.mode == .commline && agent.file == nil, "a commline agent, no mailbox")
    #expect(agent.commline?.principalID == "pid-carol", "its principal")
    #expect(agent.commline?.store == "\(world.root)/store", "its store")
    #expect(world.directory.calls == 1, "commline was asked")
    #expect(!result.stdout.contains("secret"), "the token is never shown: \(result.stdout)")
    #expect(!result.stdout.contains("cannot flip"), "nothing to flip: \(result.stdout)")
  }

  @Test(arguments: [
    ("pid-nobody", true, "principal_unknown"), ("pid-carol", false, "principal_disabled"),
  ])
  func aPrincipalCommlineDoesNotServeIsRefused(_ id: String, _ enabled: Bool, _ code: String)
    async throws
  {
    let world = try world(principal: Self.carol(enabled: enabled))
    let before = world.masterBytes

    let result = await run(world, arguments(world, principal: id))

    #expect(result.status == 3 && result.stderr.contains(code), "\(result.stderr)")
    #expect(world.masterBytes == before, "nothing changed")
  }

  @Test(arguments: [(0o644, "token_file_mode"), (nil, "token_file_missing")])
  func aTokenFileThatIsNotPrivateIsRefused(_ mode: Int?, _ code: String) async throws {
    let world = try world()
    let token = "\(world.root)/tokens/pid-carol.token"
    if let mode {
      try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: token)
    } else {
      try FileManager.default.removeItem(atPath: token)
    }

    let result = await run(world, arguments(world))

    #expect(result.status == 3 && result.stderr.contains(code), "\(result.stderr)")
  }

  @Test func aProgramThatIsNotThereIsRefused() async throws {
    let world = try world()
    var call = arguments(world)
    call[call.firstIndex(of: "/usr/bin/true") ?? 0] = "\(world.root)/no-commline"

    let result = await run(world, call)

    #expect(result.status == 3 && result.stderr.contains("binary_untrusted"), "\(result.stderr)")
  }

  @Test func withoutAnObserverTokenItSaysThatNothingWasChecked() async throws {
    let world = try world()

    let result = await run(world, arguments(world, family: "solo"))

    #expect(result.status == 0, "added: \(result.stderr)")
    #expect(world.directory.calls == 0, "nobody to ask with")
    #expect(result.stdout.contains("not checked"), "said: \(result.stdout)")
  }

  @Test func theInstalledCommlineIsTheDefault() async throws {
    let world = try world()
    var call = arguments(world, family: "solo")
    for option in ["--binary", "--store"] {
      let at = try #require(call.firstIndex(of: option), "\(option)")
      call.removeSubrange(at...(at + 1))
    }
    let base = "\(world.root)/fixture-home/Library/Application Support/commline"
    world.folder.write(
      "fixture-home/Library/Application Support/commline/bin/commline", "", mode: 0o755)

    let result = await KitMain.execute(
      tool: .settings,
      arguments: call + ["--settings-dir", world.settingsDir] + patientChannels,
      environment: ["HOME": "\(world.root)/fixture-home"],
      dependencies: world.dependencies(terminal: ScriptedTerminal(answers: ["y"])))

    #expect(result.status == 0, "added: \(result.stderr)")
    let channel = try MasterFile.parse(world.masterBytes).agents["carol"]?.commline
    #expect(channel?.binary == "\(base)/bin/commline", "the installed program")
    #expect(channel?.store == "\(base)/store", "the installed store")
  }
}
