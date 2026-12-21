import CommunicationLineSetup
import Foundation
import Testing

struct ProjectDiscoveryTests {
  private static func run(
    _ fixture: SetupFixture, mailboxes: [URL] = [], walkLimit: Int = 10_000
  ) -> DiscoveryReport {
    SetupDiscovery(
      home: fixture.home, userID: 501, launchd: fixture.launchd,
      system: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
      walkLimit: walkLimit
    ).run(DiscoveryRequest(projects: [project(fixture)], mailboxes: mailboxes))
  }

  private static func project(_ fixture: SetupFixture) -> URL {
    fixture.root.appendingPathComponent("project", isDirectory: true)
  }

  private static func add(_ path: String, _ text: String, to fixture: SetupFixture) throws {
    try fixture.write(text, to: project(fixture).appendingPathComponent(path))
  }

  private static func names(_ files: [InstructionFile], _ fixture: SetupFixture) -> [String] {
    files.map { String($0.path.dropFirst(project(fixture).path.count + 1)) }
  }

  @Test func test_projectFiles_goToTheirClient_andSharedOnesToNone() throws {
    let fixture = try SetupFixture()
    for path in ["CLAUDE.md", ".claude/CLAUDE.md", "AGENTS.md", "sub/GEMINI.md"] {
      try Self.add(path, "x", to: fixture)
    }
    try Self.add(".github/copilot-instructions.md", "x", to: fixture)

    let report = Self.run(fixture)
    let byClient = Dictionary(
      uniqueKeysWithValues: report.clients.map { ($0.id, Self.names($0.files, fixture)) })

    #expect(byClient[.claudeCode] == [".claude/CLAUDE.md", "CLAUDE.md"], "its own two names")
    #expect(byClient[.geminiCli] == ["sub/GEMINI.md"], "found below the root")
    #expect(byClient[.copilotCli] == [".github/copilot-instructions.md"], "inside .github")
    #expect(byClient[.codex] == [], "AGENTS.md is not Codex's alone")
    #expect(Self.names(report.sharedFiles, fixture) == ["AGENTS.md"], "read by several")
    #expect(
      report.clients.first { $0.id == .geminiCli }?.state == .found, "a project file is enough")
  }

  @Test func test_aFileInARepository_isSaidToBe() throws {
    let fixture = try SetupFixture()
    try Self.add("CLAUDE.md", "x", to: fixture)
    #expect(
      Self.run(fixture).clients.first?.files.first?.inGitRepository == false, "no repository yet")

    try Self.add(".git/HEAD", "ref", to: fixture)

    let after = Self.run(fixture).clients.first?.files.first?.inGitRepository
    #expect(after == true, "a .git above it")
  }

  @Test func test_theWalk_staysWithinItsBounds() throws {
    let fixture = try SetupFixture()
    for path in [
      "node_modules/CLAUDE.md", ".build/CLAUDE.md", ".git/CLAUDE.md", "a/b/c/d/CLAUDE.md",
    ] {
      try Self.add(path, "x", to: fixture)
    }
    try Self.add("elsewhere.md", "x", to: fixture)
    let outside = fixture.root.appendingPathComponent("outside")
    try fixture.write("x", to: outside.appendingPathComponent("CLAUDE.md"))
    try FileManager.default.createSymbolicLink(
      at: Self.project(fixture).appendingPathComponent("link"), withDestinationURL: outside)

    let report = Self.run(fixture)

    #expect(report.clients.flatMap(\.files).isEmpty, "skipped folders, too deep, and behind a link")
    #expect(report.truncated == false, "these bounds are the scope, not a cut")
    #expect(Self.run(fixture, walkLimit: 2).truncated, "a cut walk says so")
  }

  @Test(arguments: [
    (
      "## 2026-01-02 10:00 [A -> B: T] s\nbody\n## 2026-01-02 11:00 [B → A: T] s\n",
      MailboxFinding.Format.supported, 2
    ),
    ("## 2026-01-02 10:00 [A -> B: T] s\n## notes\n", .supportedWithUnparsed, 2),
    ("# title\nplain text\n", .unsupported, 0),
  ])
  func test_aMailboxFile_isClassifiedByItsHeaders(
    text: String, format: MailboxFinding.Format, entries: Int
  ) throws {
    let fixture = try SetupFixture()
    try Self.add("docs/team-mailbox.md", text, to: fixture)

    let mailbox = try #require(Self.run(fixture).mailboxes.first)

    #expect(mailbox.format == format, "\(text)")
    #expect(mailbox.entries == entries, "entry count")
    #expect(mailbox.addresses == (entries > 0 ? ["A", "B"] : []), "who writes to whom")
    #expect((mailbox.reason == nil) == (format != .unsupported), "a reason only for unsupported")
  }

  @Test func test_namedMailboxes_andThoseOfTheMaster_areReportedEvenWhenBroken() throws {
    let fixture = try SetupFixture()
    let gone = fixture.root.appendingPathComponent("gone.md")
    let used = fixture.root.appendingPathComponent("used.md")
    try fixture.write("\u{FFFD}", to: used)
    try Data([0xFF, 0xFE]).write(to: used)
    try fixture.write(
      #"{"version":1,"agents":{"reader":{"family":"d","mode":"file","file":{"mailbox":""#
        + used.path + #""}}}}"#,
      to: fixture.home.appendingPathComponent(".config/agent-mail/agents_settings.json"))

    let mailboxes = Self.run(fixture, mailboxes: [gone]).mailboxes

    #expect(mailboxes.map(\.path) == [gone.path, used.path], "both, sorted by path")
    #expect(mailboxes.allSatisfy { $0.format == .unsupported }, "neither can be used")
    #expect(mailboxes.map(\.agents) == [[], ["reader"]], "who uses each")
  }
}
