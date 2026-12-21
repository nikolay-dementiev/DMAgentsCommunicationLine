import CommunicationLineSetup
import CommunicationLineWire
import Foundation
import Testing

struct DiscoveryDocumentTests {
  private static func run(
    _ fixture: SetupFixture, macOS: Int = 26, projects: [URL] = []
  ) -> DiscoveryReport {
    SetupDiscovery(
      home: fixture.home, userID: 501, launchd: fixture.launchd,
      system: OperatingSystemVersion(majorVersion: macOS, minorVersion: 0, patchVersion: 0)
    ).run(DiscoveryRequest(projects: projects))
  }

  private static func text(_ report: DiscoveryReport) throws -> String {
    String(decoding: try WireCoding.encode(report.jsonValue), as: UTF8.self)
  }

  @Test func test_theDocumentOfAnEmptyHome_hasEveryField() throws {
    let text = try Self.text(Self.run(try SetupFixture()))

    let client = { (id: String) in #"{"files":[],"id":""# + id + #"","state":"not_found"}"# }
    let clients = ["claude-code", "codex", "gemini-cli", "qwen-code", "copilot-cli"].map(client)
    #expect(
      text == #"{"channel":{"reason":"nothing is set up yet","recommended":"commline"},"#
        + #""clients":["# + clients.joined(separator: ",") + #"],"#
        + #""commline":{"binary":null,"owner_token_present":false,"state":"absent","store":null},"#
        + #""mail_kit":{"agents":[],"master":"absent","state":"absent"},"mailboxes":[],"#
        + #""platform":{"os":"macOS 26.0.0","supported":true},"shared_files":[],"#
        + #""truncated":false,"unknown":[],"version":1}"#)
  }

  @Test func test_theDocumentNamesWhatWasFound() throws {
    let fixture = try SetupFixture()
    try fixture.installCommline()
    let project = fixture.root.appendingPathComponent("project", isDirectory: true)
    try fixture.write("x", to: project.appendingPathComponent("CLAUDE.md"))
    try fixture.write("plain", to: project.appendingPathComponent("mailbox.md"))

    let text = try Self.text(Self.run(fixture, projects: [project]))

    for part in [
      #""state":"stopped""#, #""scope":"project""#, #""has_mail_block":false"#,
      #""in_git_repository":false"#, #""format":"unsupported""#, #""entries":0"#,
      #""reason":"has no mail header""#, fixture.layout.clientBinary.path,
    ] {
      #expect(text.contains(part), "\(part) is in \(text)")
    }
    #expect(!text.contains("not a real token"), "the token file is never read")
  }

  @Test func test_anOldSystem_getsTheFileChannel() throws {
    let channel = Self.run(try SetupFixture(), macOS: 25).channel

    #expect(channel.recommended == .file, "commline does not run there")
  }

  @Test func test_anExistingSetup_isKept() throws {
    let fixture = try SetupFixture()
    try fixture.write(
      #"{"version":1,"agents":{"a":{"family":"d","mode":"file"}}}"#,
      to: fixture.home.appendingPathComponent(".config/agent-mail/agents_settings.json"))

    #expect(Self.run(fixture).channel.recommended == .keep, "its agents stay as they are")
  }

  @Test func test_whatCannotBeRead_givesNoAdvice() throws {
    let fixture = try SetupFixture()
    try fixture.write(
      "not json",
      to: fixture.home.appendingPathComponent(".config/agent-mail/agents_settings.json"))

    #expect(Self.run(fixture).channel.recommended == .unknown, "never guessed")
  }
}
