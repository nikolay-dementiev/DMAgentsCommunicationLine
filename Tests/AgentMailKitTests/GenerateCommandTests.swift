import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

@Suite struct GenerateCommandTests {
  private let folder = TemporaryFolder()
  private var settingsDir: String { folder.file("settings") }

  private func plantMaster(_ data: Data = MasterFixture.data()) throws {
    try FileManager.default.createDirectory(
      atPath: settingsDir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try data.write(to: URL(fileURLWithPath: "\(settingsDir)/agents_settings.json"))
  }

  private func generate(_ extra: [String] = []) async -> KitResult {
    await KitMain.execute(
      tool: .settings, arguments: ["generate", "--settings-dir", settingsDir] + extra,
      environment: [:])
  }

  @Test func generateWritesOneOwnerOnlyScriptPerAgent() async throws {
    try plantMaster()
    let result = await generate()
    #expect(result.status == 0, "exit 0: \(result.stderr)")
    for name in ["alice", "bob"] {
      let path = "\(settingsDir)/agents_settings_\(name).sh"
      #expect(
        try String(contentsOfFile: path, encoding: .utf8) == ViewScript.text(agent: name),
        "the script of \(name) is the generated text")
      let mode =
        (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?
        .intValue
      #expect(mode == 0o700, "owner only, executable")
    }
    #expect(result.stdout.contains("agents_settings_alice.sh"), "the text output names the files")
  }

  @Test func generateTwiceChangesNothing() async throws {
    try plantMaster()
    _ = await generate()
    let before = try String(
      contentsOfFile: "\(settingsDir)/agents_settings_alice.sh", encoding: .utf8)
    let again = await generate()
    #expect(again.status == 0, "a second run succeeds")
    #expect(
      try String(contentsOfFile: "\(settingsDir)/agents_settings_alice.sh", encoding: .utf8)
        == before, "and writes the same script")
  }

  @Test func aBrokenMasterWritesNoScriptAndFails() async throws {
    try plantMaster(Data("{bad".utf8))
    let result = await generate()
    #expect(result.status == 1, "a failed run exits 1")
    #expect(!folder.exists("settings/agents_settings_alice.sh"), "nothing is written")
    #expect(result.stderr.contains("master_invalid"), "the code is named")
  }

  @Test func anAgentNameThatCannotBeAScriptStopsTheWholeRun() async throws {
    try plantMaster(
      MasterFixture.data {
        var agents = $0["agents"] as? [String: Any] ?? [:]
        agents["o'neil"] = agents["bob"]
        $0["agents"] = agents
      })
    let result = await generate()
    #expect(result.status == 1, "refused")
    #expect(
      !folder.exists("settings/agents_settings_alice.sh"), "no script of any agent is written")
  }

  @Test func jsonModeReportsTheWrittenScripts() async throws {
    try plantMaster()
    let result = await generate(["--json"])
    let document = try #require(
      try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
      "stdout is a JSON object")
    #expect(document["version"] as? Int == 1, "version")
    #expect(document["written"] as? [String] == ["alice", "bob"], "the agents, sorted")
  }

  @Test func aFailureUnderJSONIsAnErrorDocumentOnStderr() async throws {
    try plantMaster(Data("{bad".utf8))
    let result = await generate(["--json"])
    #expect(result.stdout.isEmpty, "nothing on stdout")
    let error = try #require(
      (try JSONSerialization.jsonObject(with: Data(result.stderr.utf8)) as? [String: Any])?["error"]
        as? [String: Any], "an error document")
    #expect(error["code"] as? String == "master_invalid", "the code")
  }

  @Test func usageErrorsExitTwo() async throws {
    let unknown = await KitMain.execute(
      tool: .settings, arguments: ["generate", "--bogus"], environment: [:])
    #expect(unknown.status == 2, "an unknown option is a usage error")
    let none = await KitMain.execute(tool: .settings, arguments: [], environment: [:])
    #expect(none.status == 2, "no subcommand is a usage error")
    let missingDir = await KitMain.execute(
      tool: .settings, arguments: ["generate"], environment: [:])
    #expect(missingDir.status == 2, "no settings folder and no HOME is a usage error")
  }

  @Test func optionsMayComeBeforeTheSubcommand() async throws {
    let world = try ToolWorld(generate: false)
    let result = await world.run(
      .settings, ["--channel-timeout", "3", "generate"], terminal: ScriptedTerminal())
    #expect(result.status == 0, "generate after an option: \(result.stderr)")
  }
}
