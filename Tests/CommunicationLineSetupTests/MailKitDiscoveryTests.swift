import CommunicationLineInstall
import CommunicationLineSetup
import Foundation
import Testing

struct MailKitDiscoveryTests {
  private static func run(_ fixture: SetupFixture) -> DiscoveryReport {
    SetupDiscovery(
      home: fixture.home, userID: 501, launchd: fixture.launchd,
      system: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)
    ).run()
  }

  private static func master(of fixture: SetupFixture) -> URL {
    fixture.home.appendingPathComponent(".config/agent-mail/agents_settings.json")
  }

  private static let twoAgents = #"""
    {"version":1,"families":{"demo":{}},"agents":{
      "writer":{"family":"demo","mode":"commline","state_dir":"/tmp/w"},
      "reader":{"family":"demo","mode":"file","state_dir":"/tmp/r",
        "file":{"mailbox":"/tmp/demo/mailbox.md"}}}}
    """#

  @Test func test_aHomeWithoutTheMailKit_saysAbsent() throws {
    let report = Self.run(try SetupFixture())

    #expect(report.mailKit.state == .absent, "no programs and no master")
    #expect(report.mailKit.master == .absent, "no settings file")
    #expect(report.mailKit.agents.isEmpty, "nobody is listed")
  }

  @Test func test_aReadableMaster_listsItsAgentsByName() throws {
    let fixture = try SetupFixture()
    try fixture.write(Self.twoAgents, to: Self.master(of: fixture))

    let mailKit = Self.run(fixture).mailKit

    #expect(mailKit.state == .present, "a master is a mail kit in use")
    #expect(mailKit.master == .readable, "version 1")
    #expect(
      mailKit.agents == [
        MailAgentFinding(
          name: "reader", family: "demo", mode: "file", mailbox: "/tmp/demo/mailbox.md",
          stateFolder: "/tmp/r"),
        MailAgentFinding(
          name: "writer", family: "demo", mode: "commline", mailbox: nil, stateFolder: "/tmp/w"),
      ], "sorted by name")
  }

  @Test func test_installedProgramsWithoutAMaster_arePresent() throws {
    let fixture = try SetupFixture()
    try fixture.write("{}", to: MailLayout(home: fixture.home).manifestURL)

    let mailKit = Self.run(fixture).mailKit

    #expect(mailKit.state == .present, "the programs are installed")
    #expect(mailKit.master == .absent, "nothing is configured yet")
  }

  @Test(arguments: [
    (#"{"version":2,"agents":{}}"#, MailKitFinding.Master.unknownVersion),
    ("not json", .invalid),
    (#"{"version":1}"#, .invalid),
    (#"{"version":1,"agents":{"a":{"mode":"file"}}}"#, .invalid),
  ])
  func test_aMasterItCannotRead_isSaidAndListsNobody(
    text: String, expected: MailKitFinding.Master
  ) throws {
    let fixture = try SetupFixture()
    try fixture.write(text, to: Self.master(of: fixture))

    let report = Self.run(fixture)

    #expect(report.mailKit.master == expected, "\(text)")
    #expect(report.mailKit.state == .present, "something is there")
    #expect(report.mailKit.agents.isEmpty, "no half-read list")
    #expect(report.unknown.map(\.path) == [Self.master(of: fixture).path], "the file is named")
  }

  @Test func test_aMasterTooLargeToBeOne_isNotRead() throws {
    let fixture = try SetupFixture()
    try fixture.write(
      #"{"version":1,"agents":{},"x":""# + String(repeating: "a", count: 2_000_000) + #""}"#,
      to: Self.master(of: fixture))

    let report = Self.run(fixture)

    #expect(report.mailKit.master == .unknown, "over the bound")
    #expect(report.unknown.count == 1, "and said")
  }
}
