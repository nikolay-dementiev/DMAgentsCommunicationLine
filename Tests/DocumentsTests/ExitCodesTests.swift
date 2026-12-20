import AgentMailDomain
import Darwin
import AgentMailKit
import CommunicationLineCLI
import CommunicationLineService
import Testing

/// The page of exit codes against the types the programs exit with.
struct ExitCodesTests {
  @Test func test_commline_tableHasEveryStatusOfTheProgram() throws {
    let documented = try Repository.statuses(under: "commline")

    #expect(
      documented == CommandExitStatus.allCases.map(\.rawValue),
      "one row per status, in order: \(documented)")
  }

  @Test func test_commlineService_tableHasEveryStatusOfTheProgram() throws {
    let documented = try Repository.statuses(under: "commline-service")

    #expect(
      documented == [
        0, ServiceCommand.failureStatus, ServiceCommand.usageStatus,
        ServiceCommand.alreadyRunningStatus,
      ], "clean stop, then the three named statuses: \(documented)")
  }

  @Test func test_agentMail_tableHasEveryStatusOfTheFacade() throws {
    let documented = try Repository.statuses(under: "agent-mail")
    let all = (Int32(0)...20).filter { ExitStatus(rawValue: $0) != nil }

    #expect(documented == all, "one row per status: \(documented) and \(all)")
  }

  @Test func test_theSwitchKit_tableHasEveryStatusOfTheKit() throws {
    let documented = try Repository.statuses(
      under: "mail-settings, mail-flip, mail-status, mail-retire")
    let all = (Int32(0)...20).filter { KitExit(rawValue: $0) != nil }

    #expect(documented == all, "one row per status: \(documented) and \(all)")
  }

  @Test func test_mailWake_usesTheFirstFourStatusesOfTheKit() throws {
    let documented = try Repository.statuses(under: "mail-wake")

    #expect(
      documented == [KitExit.done, .failed, .usage, .refused].map(\.rawValue),
      "done, failed, usage, refused: \(documented)")
  }

  @Test func test_mailHook_tableHasTheTwoStatusesOfTheProgram() throws {
    let documented = try Repository.statuses(under: "mail-hook")

    #expect(documented == [0, 1], "an event exits 0, a wrong command line 1: \(documented)")
  }

  @Test func test_mailHook_namesTheStatusOfEachEndingSignalOfAPersonRunCommand() throws {
    let text = try Repository.text("docs/exit-codes.md")
    let signals = [SIGHUP, SIGINT, SIGTERM].map { String(128 + $0) }

    #expect(
      text.contains("| \(signals.sorted().joined(separator: ", ")) |"),
      "the row lists 128 plus each of SIGHUP, SIGINT and SIGTERM: \(signals)")
  }

  @Test func test_everyProgramHasASection() throws {
    let text = try Repository.text("docs/exit-codes.md")
    let programs = [
      "commline", "commline-service", "agent-mail", "mail-settings", "mail-flip", "mail-status",
      "mail-retire", "mail-wake", "mail-hook",
    ]

    for program in programs {
      #expect(text.contains(program), "\(program) is named on the page")
    }
  }
}
