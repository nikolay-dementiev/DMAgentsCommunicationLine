import CommunicationLineSetup
import Foundation
import Testing

private func discover(
  _ fixture: SetupFixture, projects: [URL] = [], mailboxes: [URL] = [],
  environment: [String: String] = [:]
) -> DiscoveryReport {
  SetupDiscovery(
    home: fixture.home, userID: 501, launchd: fixture.launchd,
    system: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
    environment: environment
  ).run(DiscoveryRequest(projects: projects, mailboxes: mailboxes))
}

private func master(_ fixture: SetupFixture, _ text: String) throws {
  try fixture.write(
    text, to: fixture.home.appendingPathComponent(".config/agent-mail/agents_settings.json"))
}

private func link(_ from: URL, to target: URL) throws {
  try FileManager.default.createDirectory(
    at: from.deletingLastPathComponent(), withIntermediateDirectories: true)
  try FileManager.default.createSymbolicLink(at: from, withDestinationURL: target)
}

struct LinkedFolderTests {
  @Test func test_aLinkedFolderInTheHome_isNotReadThrough() throws {
    let fixture = try SetupFixture()
    let outside = fixture.root.appendingPathComponent("outside", isDirectory: true)
    try fixture.write("x", to: outside.appendingPathComponent("CLAUDE.md"))
    try link(fixture.home.appendingPathComponent(".claude"), to: outside)

    let report = discover(fixture)

    let claude = report.clients.first { $0.id == .claudeCode }
    #expect(claude?.files.isEmpty == true, "nothing behind a link is read")
    #expect(claude?.state == .unknown, "and that is not the same as not found")
    #expect(!report.unknown.isEmpty, "the link is named")
  }

  @Test func test_whatTheWalkDoesNotEnterOrCannotJudge_isSaid() throws {
    let fixture = try SetupFixture()
    let project = fixture.root.appendingPathComponent("project", isDirectory: true)
    let linked = project.appendingPathComponent(".claude")
    try link(linked, to: fixture.root)
    let pipe = project.appendingPathComponent("pipe")
    #expect(mkfifo(pipe.path, 0o600) == 0, "the fixture has a pipe")

    let report = discover(fixture, projects: [project])

    let named = Set(report.unknown.map(\.path))
    #expect(named.contains(linked.path), "a linked folder was not looked into")
    #expect(named.contains(pipe.path), "neither a file nor a folder")
  }

  @Test func test_aProjectFileThatCannotBeRead_leavesItsClientUnknown() throws {
    let fixture = try SetupFixture()
    let project = fixture.root.appendingPathComponent("project", isDirectory: true)
    try fixture.write("x", to: project.appendingPathComponent("CLAUDE.md"), mode: 0)

    let report = discover(fixture, projects: [project])

    #expect(report.clients.first { $0.id == .claudeCode }?.state == .unknown, "not not_found")
  }

  @Test func test_overlappingFolders_andUserFiles_areListedOnce() throws {
    let fixture = try SetupFixture()
    try fixture.write("x", to: fixture.home.appendingPathComponent(".codex/AGENTS.md"))
    try fixture.write("x", to: fixture.home.appendingPathComponent("work/CLAUDE.md"))

    let report = discover(
      fixture, projects: [fixture.home, fixture.home.appendingPathComponent("work")])

    #expect(report.sharedFiles.isEmpty, "a user file is not a project's")
    #expect(
      report.clients.first { $0.id == .claudeCode }?.files.count == 1, "found once, not twice")
  }
}

struct HostileMasterTests {
  @Test(arguments: [
    #""file":"x""#, #""file":{"mailbox":5}"#, #""file":{"mailbox":"notes.md"}"#,
  ])
  func test_aMailboxTheMasterDoesNotNameProperly_makesItInvalid(file: String) throws {
    let fixture = try SetupFixture()
    try master(
      fixture, #"{"version":1,"agents":{"a":{"family":"d","mode":"file","# + file + "}}}")

    let report = discover(fixture)

    #expect(report.mailKit.master == .invalid, "\(file) is not a shape the kit writes")
    #expect(report.mailboxes.isEmpty, "nothing is opened from it")
  }

  @Test func test_aMasterThatPointsAtATokenOrAnyOtherFile_isNotFollowedThere() throws {
    let fixture = try SetupFixture()
    try fixture.installCommline()
    let other = fixture.root.appendingPathComponent("secret.token")
    try fixture.write("## 2026-01-01 00:00 [A -> B: T] s\n", to: other)
    let token = fixture.layout.ownerTokenURL.path
    let agent = { (name: String, path: String) in
      "\"\(name)\":{\"family\":\"d\",\"mode\":\"file\",\"file\":{\"mailbox\":\"\(path)\"}}"
    }
    try master(
      fixture,
      "{\"version\":1,\"agents\":{\(agent("a", token)),\(agent("b", other.path))}}")

    let mailboxes = discover(fixture, mailboxes: [URL(fileURLWithPath: token)]).mailboxes

    #expect(mailboxes.count == 2, "both are reported")
    #expect(mailboxes.allSatisfy { $0.format == .unsupported && $0.addresses.isEmpty }, "unread")
  }

  @Test func test_aLineThatWouldStallThePattern_isCountedNotMatched() throws {
    let fixture = try SetupFixture()
    let mailbox = fixture.root.appendingPathComponent("mailbox.md")
    let long = "## 2026-01-01 00:00 [" + String(repeating: "a -> b: ", count: 50_000)
    try fixture.write("## 2026-01-01 00:00 [A -> B: T] s\n" + long + "\n", to: mailbox)

    let found = discover(fixture, mailboxes: [mailbox]).mailboxes.first

    #expect(found?.entries == 2, "both entries are counted")
    #expect(found?.format == .supportedWithUnparsed, "the long one is not parsed")
  }

  @Test func test_aMovedSettingsFolder_isReadThere() throws {
    let fixture = try SetupFixture()
    let moved = fixture.root.appendingPathComponent("moved", isDirectory: true)
    try fixture.write(
      #"{"version":1,"agents":{"a":{"family":"d","mode":"file"}}}"#,
      to: moved.appendingPathComponent("agents_settings.json"))

    let report = discover(fixture, environment: ["AGENT_MAIL_SETTINGS_DIR": moved.path])

    #expect(report.mailKit.agents.map(\.name) == ["a"], "the folder the mail programs use")
    #expect(report.channel.recommended == .keep, "not: nothing is set up yet")
  }
}
