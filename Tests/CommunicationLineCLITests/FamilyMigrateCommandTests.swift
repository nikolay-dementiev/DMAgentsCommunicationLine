import CommunicationLineCLI
import CommunicationLineInstall
import Foundation
import Testing

/// `commline family migrate`: its words, options and exit statuses. The migration itself is the
/// host's and is tested against a real service.
struct FamilyMigrateCommandTests {
  private struct Refused: Error, CustomStringConvertible {
    var description: String { "refused for a reason" }
  }

  private func migrate(
    _ extra: [String], host: FakeHost = FakeHost(result: .success(["family: example"])),
    token: TokenFileFixture = TokenFileFixture()
  ) -> (status: Int32, harness: CLIHarness) {
    defer { token.remove() }
    let harness = CLIHarness(host: host)
    let status = harness.run(["--token-file", token.path, "family", "migrate"] + extra)
    return (status, harness)
  }

  @Test func test_familyMigrate_runsTheMigrationOnTheHost_andPrintsItsReport() {
    let outcome = migrate(["--store", "/s", "--plan", "/p.json", "--home", "/h"])

    #expect(outcome.status == 0, "a finished migration exits 0")
    #expect(
      outcome.harness.host.migrations == [
        FakeHost.MigrationCall(
          store: "/s", home: "/h", ownerToken: "tok-0123456789", planFile: "/p.json",
          dryRun: false, asJSON: false)
      ], "the host gets the store, the home, the owner token and the plan as given")
    #expect(outcome.harness.standardOutput == "family: example\n", "the report, line by line")
    #expect(outcome.harness.connectedSockets.isEmpty, "the host talks to the service itself")
  }

  @Test func test_dryRunAndJSON_arePassedOn_butNotTogether() {
    let dry = migrate(["--store", "/s", "--plan", "/p.json", "--dry-run"])
    let json = migrate(["--store", "/s", "--plan", "/p.json", "--json"])
    let both = migrate(["--store", "/s", "--plan", "/p.json", "--dry-run", "--json"])

    #expect(dry.harness.host.migrations.first?.dryRun == true, "--dry-run reaches the host")
    #expect(json.harness.host.migrations.first?.asJSON == true, "--json reaches the host")
    #expect(both.status == CommandExitStatus.usage.rawValue, "the two together are a usage error")
    #expect(both.harness.host.migrations.isEmpty, "and nothing was run")
  }

  @Test func test_aWrongCommandLine_isAUsageError_andRunsNothing() {
    let wrong: [[String]] = [
      ["--plan", "/p.json"], ["--store", "/s"], ["--store", "/s", "--plan", "/p.json", "extra"],
      ["--store", "/s", "--plan", "/p.json", "--family", "example"],
      ["--store", "/s", "--plan", "/p.json", "--socket", "/x.sock"],
    ]
    for arguments in wrong {
      let outcome = migrate(arguments)

      #expect(
        outcome.status == CommandExitStatus.usage.rawValue, "\(arguments) is a usage error")
      #expect(outcome.harness.host.migrations.isEmpty, "\(arguments) ran nothing")
    }
  }

  @Test func test_theUsageLine_showsEveryOptionTheCommandTakes() {
    let outcome = migrate(["--store", "/s", "--plan", "/p.json", "--family", "example"])

    for option in ["--store", "--plan", "--dry-run", "--json", "--home", "--token-file"] {
      #expect(
        outcome.harness.standardError.contains(option),
        "the usage line names \(option): \(outcome.harness.standardError)")
    }
  }

  @Test func test_aRefusedPlanFile_exitsWithTheUsageStatus_andNamesTheFileAndTheField() {
    let error = FamilyPlanError(
      file: "/p.json", field: "agents[1].name", reason: "must not be empty")
    let outcome = migrate(
      ["--store", "/s", "--plan", "/p.json"], host: FakeHost(result: .failure(error)))

    #expect(outcome.status == CommandExitStatus.usage.rawValue, "a plan problem is a usage error")
    #expect(outcome.harness.standardOutput.isEmpty, "nothing is printed as a result")
    #expect(
      outcome.harness.standardError.contains("/p.json")
        && outcome.harness.standardError.contains("agents[1].name"),
      "the file and the field are on stderr: \(outcome.harness.standardError)")
    #expect(
      outcome.harness.standardError.hasSuffix("commline: see commline family migrate --help\n"),
      "a usage error points at the help: \(outcome.harness.standardError)")
  }

  @Test func test_aFailedMigration_exitsWithTheFailureStatus_andSaysWhyOnStandardError() {
    let outcome = migrate(
      ["--store", "/s", "--plan", "/p.json"], host: FakeHost(result: .failure(Refused())))

    #expect(outcome.status == CommandExitStatus.failure.rawValue, "a failure is a failure")
    #expect(outcome.harness.standardOutput.isEmpty, "standard output stays empty")
    #expect(
      outcome.harness.standardError.contains("refused for a reason"), "the reason is on stderr")
  }

  @Test func test_withoutAnOwnerToken_nothingIsRun() {
    let harness = CLIHarness(host: FakeHost(result: .success([])))

    let status = harness.run(["family", "migrate", "--store", "/s", "--plan", "/p.json"])

    #expect(status == CommandExitStatus.tokenInput.rawValue, "no token, no run")
    #expect(harness.host.migrations.isEmpty, "the host was not asked")
  }
}
