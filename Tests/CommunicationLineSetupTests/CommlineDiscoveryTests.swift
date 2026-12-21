import CommunicationLineInstall
import CommunicationLineSetup
import Foundation
import Testing

struct CommlineDiscoveryTests {
  private static func run(_ fixture: SetupFixture, macOS: Int = 26) -> DiscoveryReport {
    SetupDiscovery(
      home: fixture.home, userID: 501, launchd: fixture.launchd,
      system: OperatingSystemVersion(majorVersion: macOS, minorVersion: 1, patchVersion: 0)
    ).run()
  }

  @Test func test_anEmptyHome_hasNoCommline() throws {
    let fixture = try SetupFixture()

    let report = Self.run(fixture)

    #expect(report.commline.state == .absent, "nothing is installed")
    #expect(report.commline.binary == nil, "no program to name")
    #expect(report.commline.ownerTokenPresent == false, "no store, no token")
    #expect(report.unknown.isEmpty, "an empty home is fully understood")
    #expect(fixture.launchd.changes.isEmpty, "launchd is only asked")
  }

  @Test func test_anInstallWithItsServiceLoaded_isRunning() throws {
    let fixture = try SetupFixture()
    try fixture.installCommline()
    fixture.loadOwnService()

    let commline = Self.run(fixture).commline

    #expect(commline.state == .running, "the loaded job is this home's service")
    #expect(commline.binary == fixture.layout.clientBinary.path, "the program to call")
    #expect(commline.store == fixture.layout.storeFolder.path, "the store to pass")
    #expect(commline.ownerTokenPresent == true, "the token file exists")
  }

  @Test func test_anInstallWithNoLoadedService_isStopped() throws {
    let fixture = try SetupFixture()
    try fixture.installCommline()

    #expect(Self.run(fixture).commline.state == .stopped, "installed, nothing loaded")
  }

  @Test func test_launchdThatGivesNoAnswer_makesTheStateUnknownAndSaysWhy() throws {
    let fixture = try SetupFixture()
    try fixture.installCommline()
    fixture.launchd.failure = .launchdNotRun("launchctl could not be started")

    let report = Self.run(fixture)

    #expect(report.commline.state == .unknown, "never taken for stopped")
    #expect(report.unknown.count == 1, "the reason is listed")
  }

  @Test func test_aServiceLoadedFromAnotherHome_isNotTakenForThisOne() throws {
    let fixture = try SetupFixture()
    fixture.launchd.job = LoadedJob(plistPath: "/tmp/other.plist", programPath: "/tmp/other")

    let report = Self.run(fixture)

    #expect(report.commline.state == .unknown, "a service exists that this home did not install")
    #expect(report.unknown.first?.path == "/tmp/other.plist", "names what is loaded")
  }

  @Test(arguments: [(25, false), (26, true), (27, true)])
  func test_thePlatform_isSupportedFromMacOS26(major: Int, supported: Bool) throws {
    let platform = Self.run(try SetupFixture(), macOS: major).platform

    #expect(platform.supported == supported, "macOS \(major)")
    #expect(platform.os == "macOS \(major).1.0", "the version found")
  }
}

struct UnclearInstallTests {
  private static func run(_ fixture: SetupFixture) -> DiscoveryReport {
    SetupDiscovery(
      home: fixture.home, userID: 501, launchd: fixture.launchd,
      system: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)
    ).run()
  }

  @Test func test_aLinkWhereTheStoreShouldBe_isUnknownNeverAbsent() throws {
    let fixture = try SetupFixture()
    try FileManager.default.createDirectory(
      at: fixture.layout.supportFolder, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: fixture.layout.storeFolder.path, withDestinationPath: fixture.root.path)

    let report = Self.run(fixture)

    #expect(report.commline.state == .unknown, "what a link points at was not looked at")
    #expect(report.commline.store == nil, "no store to pass on")
    #expect(
      report.unknown.contains { $0.path == fixture.layout.storeFolder.path }, "the link is named")
  }
}
