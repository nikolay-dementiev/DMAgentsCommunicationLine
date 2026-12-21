import AgentMailApplication
import AgentMailNotifierExchange
import AgentMailWake
import AgentMailWakeState
import Foundation
import Testing

/// Stands for `open` and the program it starts: it reads the request and writes the answer.
private final class PlayedProgram: ProcessRunner, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [ProcessSpec] = []
  private var taken: [NotifierRequest] = []
  let folder: ExchangeFolder
  /// Nil when the program never answers.
  var answer: NotifierOutcome? = .shown
  var openStatus: Int32 = 0

  init(folder: ExchangeFolder) { self.folder = folder }
  var specs: [ProcessSpec] { lock.withLock { recorded } }
  var requests: [NotifierRequest] { lock.withLock { taken } }

  func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
    lock.withLock { recorded.append(spec) }
    if openStatus == 0, let answer, let claimed = try folder.claimRequest() {
      lock.withLock { taken.append(claimed.request) }
      try folder.write(
        NotifierResult(outcome: answer), to: ExchangeFolder.resultName(claimed.id))
    }
    return ProcessResult(
      status: openStatus, stdout: Data(), stderr: Data(), timedOut: false, truncated: false)
  }
}

private final class Rig {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(
    "ntf-" + UUID().uuidString.prefix(8))
  let paths: NotifierPaths
  let program: PlayedProgram
  let notifier: ProgramNotifier
  var folder: ExchangeFolder { ExchangeFolder(path: paths.exchange) }

  init(installed: Bool = true) throws {
    paths = NotifierPaths(home: home.path)
    program = PlayedProgram(folder: ExchangeFolder(path: paths.exchange))
    notifier = ProgramNotifier(
      paths: paths, runner: program, now: { Date(timeIntervalSince1970: 1_000) }, pause: { _ in })
    if installed {
      // As the install leaves them.
      try FileManager.default.createDirectory(
        atPath: paths.folder, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try FileManager.default.createDirectory(atPath: paths.app, withIntermediateDirectories: true)
    }
  }
  deinit {
    do { try FileManager.default.removeItem(at: home) } catch {
      print("could not remove \(home.path): \(error)")
    }
  }

  func left() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: paths.exchange).sorted()
  }
}

private let notice: WakeNotice = {
  var notice = WakeNotice(
    title: "ann has 1 unhandled mail", countsTitle: "Mail waits for 1 agent",
    body: "secret body", keys: ["k"], id: "agent.k")
  notice.waiting = [
    WaitingRow(name: "ann", family: "shop", count: 1, since: Date(timeIntervalSince1970: 900))
  ]
  return notice
}()

struct NotifierTests {
  @Test func test_theTextGoesByFile_andNeverInTheArguments() async throws {
    let rig = try Rig()

    let outcome = await rig.notifier.show(notice)

    let spec = try #require(rig.program.specs.first, "one program was run")
    #expect(outcome == .shown, "the program said shown")
    #expect(spec.executable == "/usr/bin/open", "the system program by its full path")
    #expect(
      spec.arguments == ["-n", "-g", "-j", "-a", rig.paths.app, "--args", "--handle-request"],
      "a fixed word and nothing of the notice")
    let request = try #require(rig.program.requests.first, "a request was there to take")
    #expect(request.body == "secret body", "the text went by the file")
    #expect(request.countsTitle == "Mail waits for 1 agent", "with the title without names")
    #expect(try rig.left() == [ExchangeFolder.windowName], "request and result are gone")
    let window = try rig.folder.read(WaitingSnapshot.self, from: ExchangeFolder.windowName)
    #expect(window.agents.first?.sinceMs == 900_000, "the window knows since when")
    #expect(window.asOfMs == 1_000_000, "and how old it is")
  }

  @Test func test_anAnswerThatIsNotShown_isItsOwnCategory() async throws {
    let rig = try Rig()
    rig.program.answer = .permissionDenied

    let outcome = await rig.notifier.show(notice)

    #expect(outcome == .failed(category: "permission_denied"), "never counted as shown")
  }

  @Test func test_aProgramThatIsMissing_refusesToOpen_orNeverAnswers_isNotShown() async throws {
    let missing = try Rig(installed: false)
    let absent = await missing.notifier.show(notice)
    let refused = try Rig()
    refused.program.openStatus = 1
    let notOpened = await refused.notifier.show(notice)
    let silent = try Rig()
    silent.program.answer = nil
    let unanswered = await silent.notifier.show(notice)

    #expect(absent == .failed(category: "not_installed"), "no bundle")
    #expect(missing.program.specs.isEmpty, "and nothing was started")
    #expect(notOpened == .failed(category: "not_started"), "open failed")
    #expect(unanswered == .failed(category: "not_started"), "no answer in time")
    #expect(try silent.left() == [ExchangeFolder.windowName], "a late program finds no request")
  }

  @Test func test_aNoticeAboutNobody_leavesTheWindowAsItWas() async throws {
    let rig = try Rig()
    _ = await rig.notifier.show(notice)

    _ = await rig.notifier.show(
      WakeNotice(title: "t", countsTitle: "t", body: "b", keys: [], id: "system"))

    let window = try rig.folder.read(WaitingSnapshot.self, from: ExchangeFolder.windowName)
    #expect(window.agents.map(\.name) == ["ann"], "the mail still waits")
  }

  @Test func test_anExchangeThatCannotBeTrusted_isNamedAsSuch() async throws {
    let rig = try Rig()
    try rig.folder.create()
    #expect(chmod(rig.paths.exchange, 0o755) == 0, "opened to others")

    let outcome = await rig.notifier.show(notice)

    #expect(outcome == .failed(category: "exchange_untrusted"), "the cause is not lost")
  }

  @Test func test_permissionReadAfterARefusal_thatShows_allowsAnotherAttempt() throws {
    let rig = try Rig()
    let before = Date(timeIntervalSince1970: 500)
    #expect(!rig.notifier.allowedSince(before), "nothing was ever read")
    try rig.folder.create()
    for (style, expected) in [(NotificationPermission.Style.none, false), (.banner, true)] {
      try rig.folder.write(
        NotificationPermission(
          authorization: .authorized, style: style, previews: .never, readAtMs: 600_000),
        to: ExchangeFolder.settingsName)
      #expect(rig.notifier.allowedSince(before) == expected, "style \(style)")
    }
    #expect(
      !rig.notifier.allowedSince(Date(timeIntervalSince1970: 700)), "an older reading says nothing")
  }
}
