import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation
import Testing

/// launchd holds one commline for an account: a service of another home is a fact of its own.
struct OtherHomeServiceTests {
  private func elsewhere() throws -> SetupFixture {
    let fixture = try SetupFixture()
    fixture.launchd.job = LoadedJob(plistPath: "/tmp/other.plist", programPath: "/tmp/other")
    return fixture
  }

  private func report(_ fixture: SetupFixture) -> DiscoveryReport {
    SetupDiscovery(
      home: fixture.home, userID: 501, launchd: fixture.launchd,
      system: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
      walkLimit: 10_000
    ).run(DiscoveryRequest(projects: [], mailboxes: []))
  }

  private func plan(_ fixture: SetupFixture, channel: String) throws -> SetupPlan {
    let data = Data(
      (#"{"version":1,"channel":""# + channel + #"","mailbox_folder":"/tmp/boxes","#
        + #""groups":[{"name":"demo","agents":["#
        + #"{"name":"writer","client":"claude-code","folder":"/tmp/p"}]}]}"#).utf8)
    return try SetupPlanner(home: fixture.home, discovery: report(fixture))
      .plan(
        SetupAnswers.parse(data), data: data, existing: ExistingAccess(), planPath: "/tmp/plan.json"
      )
  }

  @Test func test_discover_namesTheState_andAdvisesTheFileChannel() throws {
    let found = report(try elsewhere())

    #expect(found.commline.state.rawValue == "other_home", "known, not unknown")
    #expect(found.channel.recommended == .file, "commline cannot run here")
    #expect(found.channel.reason.contains("another home"), "and says why: \(found.channel.reason)")
    #expect(found.unknown.isEmpty, "nothing was left unread")
  }

  @Test func test_aPlanForTheFileChannel_goesOn() throws {
    let made = try plan(try elsewhere(), channel: "file")

    #expect(made.steps.first?.arguments.contains("--mail-only") == true, "the mail programs only")
  }

  @Test func test_aPlanForCommline_isRefused_andSaysWhatToDo() throws {
    let fixture = try elsewhere()
    var failures: [CheckFailure] = []
    do { _ = try plan(fixture, channel: "commline") } catch let refused as PlanRefused {
      failures = refused.failures
    }

    #expect(failures.map(\.code.rawValue) == ["commline_other_home"], "\(failures)")
    #expect(failures.first?.reason.contains("file channel") == true, "a way out: \(failures)")
  }

  @Test func test_theOwnService_namedThroughALink_isNotTakenForAnotherHome() throws {
    let fixture = try SetupFixture()
    try fixture.installCommline()
    try fixture.write("", to: fixture.layout.serviceBinary, mode: 0o700)
    try fixture.write("", to: fixture.layout.plistURL)
    let link = fixture.root.appendingPathComponent("other-name", isDirectory: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.home)
    let named = HostLayout(home: link)
    fixture.launchd.job = LoadedJob(
      plistPath: named.plistURL.path, programPath: named.serviceBinary.path)

    #expect(report(fixture).commline.state == .running, "as install judges the same job")
  }
}
