import CommunicationLineSetup
import Foundation
import Testing

struct ClientDiscoveryTests {
  private static func run(
    _ fixture: SetupFixture, environment: [String: String] = [:]
  ) -> DiscoveryReport {
    SetupDiscovery(
      home: fixture.home, userID: 501, launchd: fixture.launchd,
      system: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
      environment: environment
    ).run()
  }

  private static func client(_ id: ClientID, in report: DiscoveryReport) -> ClientFinding? {
    report.clients.first { $0.id == id }
  }

  @Test func test_anEmptyHome_listsEveryKnownClientAsNotFound() throws {
    let clients = Self.run(try SetupFixture()).clients

    #expect(clients.map(\.id) == ClientID.allCases, "one row per known client")
    #expect(clients.allSatisfy { $0.state == .notFound }, "none is installed")
  }

  @Test(arguments: [
    (ClientID.claudeCode, ".claude/CLAUDE.md"), (.codex, ".codex/AGENTS.md"),
    (.geminiCli, ".gemini/GEMINI.md"), (.qwenCode, ".qwen/QWEN.md"),
    (.copilotCli, ".copilot/copilot-instructions.md"),
  ])
  func test_aClientFolder_isFoundWithItsUserFile(id: ClientID, path: String) throws {
    let fixture = try SetupFixture()
    let file = fixture.home.appendingPathComponent(path)
    try fixture.write("rules", to: file)

    let found = Self.client(id, in: Self.run(fixture))

    #expect(found?.state == .found, "\(id.rawValue) has its folder")
    #expect(
      found?.files.map(\.path) == [file.path], "the file \(id.rawValue) reads for every project")
    #expect(found?.files.first?.scope == .user, "it is the user's, not a project's")
    #expect(found?.files.first?.bytes == 5, "its size")
    #expect(found?.files.first?.hasMailBlock == false, "no block of setup in it")
  }

  @Test func test_aBlockOfSetup_isSeen() throws {
    let fixture = try SetupFixture()
    try fixture.write(
      "a\n<!-- commline-mail:begin -->\nb\n",
      to: fixture.home.appendingPathComponent(".claude/CLAUDE.md"))

    let found = Self.client(.claudeCode, in: Self.run(fixture))

    #expect(found?.files.first?.hasMailBlock == true, "the marker is there")
  }

  @Test(arguments: [
    (ClientID.claudeCode, "CLAUDE_CONFIG_DIR"), (.codex, "CODEX_HOME"),
    (.geminiCli, "GEMINI_CLI_HOME"), (.qwenCode, "QWEN_HOME"), (.copilotCli, "COPILOT_HOME"),
  ])
  func test_aVariableThatMovesAClient_makesItUnknown(id: ClientID, variable: String) throws {
    let report = Self.run(try SetupFixture(), environment: [variable: "/tmp/elsewhere"])

    #expect(Self.client(id, in: report)?.state == .unknown, "\(variable) moves its files")
    #expect(report.unknown.map(\.path) == [variable], "and the variable is named")
  }

  @Test(arguments: [(ClientID.geminiCli, ".gemini"), (.qwenCode, ".qwen")])
  func test_aSettingThatRenamesTheInstructionFile_makesTheClientUnknown(
    id: ClientID, folder: String
  ) throws {
    let fixture = try SetupFixture()
    let settings = fixture.home.appendingPathComponent(folder + "/settings.json")
    try fixture.write(#"{"context":{"fileName":"OTHER.md"}}"#, to: settings)

    let report = Self.run(fixture)

    #expect(Self.client(id, in: report)?.state == .unknown, "the name it reads is not the usual one")
    #expect(report.unknown.map(\.path) == [settings.path], "the setting is named")
  }
}
