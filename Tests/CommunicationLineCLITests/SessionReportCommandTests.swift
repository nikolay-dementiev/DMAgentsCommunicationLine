import CommunicationLineApplication
import CommunicationLineCLI
import CommunicationLineDomain
import CommunicationLineStart
import CommunicationLineWire
import Foundation
import Testing

/// The session file that `presence report` keeps for the starter, against a fake service.
final class SessionReportCommandTests {
  private let store: URL
  private let token = TokenFileFixture()

  init() throws {
    store = URL(
      fileURLWithPath: "/tmp/cls-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: false)
  }

  deinit {
    token.remove()
    try? FileManager.default.removeItem(at: store)
  }

  private var files: SessionFiles { SessionFiles(storeFolder: store) }
  private var consent: ConsentStore { ConsentStore(storeFolder: store) }

  private func records() throws -> [SessionRecord] { try files.listing().records }

  private static let idle = [
    "--turn", "idle", "--end", "finished", "--background", "none", "--permissions", "asked",
  ]
  private static let busy = ["--turn", "busy", "--background", "unknown", "--permissions", "asked"]

  private func harness(
    refusing refused: Set<String> = [], processes: [Int32: Int64] = [4321: 99],
    inbox: String? = "/tmp/inbox-1"
  ) -> CLIHarness {
    CLIHarness(inbox: inbox, processes: FixedProcesses(processes)) { request in
      if refused.contains(request.operation) {
        return .failure(code: .unknownToken, message: "no")
      }
      guard request.operation == "whoami" else { return .success(.object([:])) }
      return .success(.object(["kind": .string("principal"), "principal_id": .string("a-1")]))
    }
  }

  @discardableResult
  private func report(
    _ harness: CLIHarness, _ rest: [String], state: String = "open", to: [String]? = nil
  ) -> Int32 {
    harness.run(
      (to ?? ["--store", store.path]) + [
        "--token-file", token.path, "presence", "report", "--client", "claude-code", "--coverage",
        "wakes", "--session-id", "s1", "--state", state, "--client-pid", "4321",
      ] + rest)
  }

  @Test func test_nobodySwitchedOn_asksNothingMoreAndWritesNothing() {
    let harness = harness()

    let status = report(harness, Self.idle)

    #expect(status == 0, "\(harness.standardError)")
    #expect(harness.connection.requests.map(\.operation) == ["presence.report"], "no second ask")
    #expect(!FileManager.default.fileExists(atPath: store.path + "/start"), "no folder")
  }

  @Test func test_anAgentSwitchedOn_getsAFileWithWhatTheSessionSaid() throws {
    let number = try consent.add(PrincipalID("a-1"), madeRules: []).number
    let harness = harness()

    let status = report(harness, Self.idle)

    #expect(status == 0 && harness.standardOutput == "ok\n", "\(harness.standardError)")
    #expect(harness.connection.requests.map(\.operation) == ["presence.report", "whoami"], "order")
    let record = try #require(try records().first, "one record was written")
    #expect(record.agent == PrincipalID("a-1") && record.consent == number, "whose, and since")
    #expect(record.sessionID == "s1", "session")
    #expect(record.process == ClientProcess(id: 4321, startMilliseconds: 99), "process")
    #expect(record.turn == .idle && record.end == .finished, "turn")
    #expect(record.background == .none && record.permissions == .asked, "facts")
    #expect(record.inbox == "/tmp/inbox-1", "address")
  }

  @Test func test_anotherAgentSwitchedOn_writesNothingForTheCaller() throws {
    try consent.add(PrincipalID("b-2"), madeRules: [])

    let status = report(harness(), Self.idle)

    #expect(status == 0, "reported")
    #expect(try records().isEmpty, "no consent, no file")
  }

  @Test func test_anEndedSession_losesItsFile() throws {
    try consent.add(PrincipalID("a-1"), madeRules: [])
    report(harness(), Self.idle)
    #expect(try records().count == 1, "written")

    let status = report(harness(), ["--turn", "idle"], state: "ended")

    #expect(status == 0, "reported")
    #expect(try records().isEmpty, "gone")
  }

  /// A file that still says the turn is over must not outlive the start of the next one.
  @Test func test_aBusyTurn_removesTheFileBeforeAnythingCanFail() throws {
    try consent.add(PrincipalID("a-1"), madeRules: [])
    report(harness(), Self.idle)
    #expect(try records().count == 1, "idle is on file")

    let status = report(harness(refusing: ["presence.report"]), Self.busy)

    #expect(status != 0, "the report itself failed")
    #expect(try records().isEmpty, "nothing says idle any more")
  }

  @Test func test_anIdleReport_whoseAgentCannotBeAsked_leavesTheBusyFile() throws {
    try consent.add(PrincipalID("a-1"), madeRules: [])
    report(harness(), Self.busy)
    let harness = harness(refusing: ["whoami"])

    let status = report(harness, Self.idle)

    #expect(status == 0, "the report was made")
    #expect(try records().map(\.turn) == [.busy], "the turn stays open")
    #expect(harness.standardError.contains("session file"), "\(harness.standardError)")
  }

  @Test func test_aFailedWrite_isSaidAndChangesNoStatus() throws {
    try consent.add(PrincipalID("a-1"), madeRules: [])
    FileManager.default.createFile(atPath: store.path + "/start/sessions", contents: Data())
    let harness = harness()

    let status = report(harness, Self.idle)

    #expect(status == 0 && harness.standardOutput == "ok\n", "the report stands")
    #expect(harness.standardError.contains("session file"), "\(harness.standardError)")
  }

  @Test func test_aConsentFileOthersCanRead_isSaidAndWritesNothing() throws {
    try consent.add(PrincipalID("a-1"), madeRules: [])
    chmod(store.path + "/start/consent.json", 0o644)
    let harness = harness()

    let status = report(harness, Self.idle)

    #expect(status == 0, "the report stands")
    #expect(try records().isEmpty, "nothing on an untrusted file")
    #expect(harness.standardError.contains("session file"), "\(harness.standardError)")
  }

  @Test func test_aHookThatSaysNoFacts_writesNoFile() throws {
    try consent.add(PrincipalID("a-1"), madeRules: [])

    let status = report(harness(), ["--turn", "idle"])

    #expect(status == 0, "an older hook keeps reporting")
    #expect(try records().isEmpty, "nothing to judge by")
  }

  @Test func test_aProcessThatIsGone_writesNoFile() throws {
    try consent.add(PrincipalID("a-1"), madeRules: [])

    report(harness(processes: [:]), Self.idle)

    #expect(try records().isEmpty, "no process, no session")
  }

  /// With `--socket` there is no store folder to keep the file in.
  @Test func test_aReportToASocket_writesNothing() throws {
    try consent.add(PrincipalID("a-1"), madeRules: [])
    let harness = harness()

    let status = report(harness, Self.idle, to: ["--socket", store.path + "/commline.sock"])

    #expect(status == 0, "\(harness.standardError)")
    #expect(harness.connection.requests.map(\.operation) == ["presence.report"], "only that")
    #expect(try records().isEmpty, "no file")
  }

  @Test(arguments: [
    ["--end", "done"], ["--background", "maybe"], ["--permissions", "yes"],
  ])
  func test_anUnknownValue_isAUsageErrorAndNothingIsSent(_ option: [String]) {
    let harness = harness()

    let status = report(harness, ["--turn", "idle"] + option)

    #expect(status == CommandExitStatus.usage.rawValue, "\(option)")
    #expect(harness.connection.requests.isEmpty, "nothing sent")
  }
}

private struct FixedProcesses: ProcessInspecting {
  let starts: [Int32: Int64]

  init(_ starts: [Int32: Int64]) { self.starts = starts }

  func process(of id: Int32) -> RunningProcess? {
    starts[id].map { RunningProcess(startMilliseconds: $0, userID: getuid()) }
  }
}
