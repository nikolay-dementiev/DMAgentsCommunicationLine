import CommunicationLineCLI
import CommunicationLineWire
import Darwin
import Foundation
import Testing

/// `autostart stop`, `resume`, `status` and `log`: the stop of the person and the view of what was
/// started.
struct AutostartControlCommandTests {
  private let folder: URL
  private let store: [String]

  init() throws {
    folder = URL(
      fileURLWithPath: "/tmp/cla-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    store = ["--store", folder.path]
    FileManager.default.createFile(atPath: folder.path + "/commline.sqlite", contents: Data())
  }

  private var stopFile: String { folder.path + "/autostart.stop" }
  private var isStopped: Bool { FileManager.default.fileExists(atPath: stopFile) }

  private func ownerToken() {
    let path = folder.path + "/owner.token"
    FileManager.default.createFile(atPath: path, contents: Data("tok-owner-0123456789\n".utf8))
    chmod(path, 0o600)
  }

  private static func row(
    _ start: Int64, agent: String, warmth: String = "cold", cents: Int64 = 300,
    letters: Int64 = 1, outcome: WireValue = .null, left: WireValue = .null
  ) -> WireValue {
    .object([
      "start": .integer(start), "agent": .string(agent), "kind": .string("wake"),
      "warmth": .string(warmth), "reserved_cents": .integer(cents), "used_cents": .null,
      "letters": .integer(letters), "reserved_at_ms": .integer(1_800_000_000_000 + start),
      "posted_at_ms": .null, "activity_at_ms": .null, "ended_at_ms": .null,
      "outcome": outcome, "left": left,
    ])
  }

  private static func page(_ rows: [WireValue], next: Int64? = nil) -> WireResponse {
    .success(
      .object(["starts": .array(rows), "next": next.map { .integer($0) } ?? .null]))
  }

  private static let ownerAnswer = WireResponse.success(
    .object(["version": .integer(1), "kind": .string("owner")]))

  private static let unreachable: @Sendable (WireRequest) throws -> WireResponse = { _ in
    throw ServiceConnectionError.unreachable("connect: refused")
  }

  private func harness(
    answer: @escaping @Sendable (WireRequest) throws -> WireResponse = { _ in
      AutostartControlCommandTests.page([])
    }
  ) -> CLIHarness {
    CLIHarness(stdin: "tok-from-stdin-0123456789\n", answer: answer)
  }

  private static let principals = WireResponse.success(
    .object([
      "principals": .array([
        .object(["id": .string("p-1"), "family": .string("A"), "name": .string("alpha")])
      ])
    ]))

  /// A service with one known agent and one start of each of two agents.
  private func namingHarness(namesAnswer: WireResponse? = nil) -> CLIHarness {
    ownerToken()
    let names = namesAnswer ?? Self.principals
    return harness { request in
      request.operation == "principal.list"
        ? names : Self.page([Self.row(5, agent: "p-1"), Self.row(4, agent: "p-2")])
    }
  }

  private func cleanUp() { try? FileManager.default.removeItem(at: folder) }

  // MARK: - stop

  @Test func test_stop_needsNeitherServiceNorToken_andWorksTwice() {
    defer { cleanUp() }
    let cli = harness(answer: Self.unreachable)

    let first = cli.run(store + ["autostart", "stop"])
    let second = cli.run(store + ["autostart", "stop"])

    #expect(first == 0 && second == 0, "both succeed: \(cli.standardError)")
    #expect(isStopped, "the file is there")
    #expect(cli.connection.requests.isEmpty, "no token, so nothing is asked")
    #expect(cli.standardOutput.contains("autostart resume"), "how to go on")
    #expect(
      cli.standardOutput.contains("a turn that has already begun goes on"),
      "what it does not do")
    #expect(cli.standardOutput.contains("open starts: not known"), "says it could not look")
  }

  @Test func test_stop_listsTheOpenStarts_withTheOwnerTokenOfTheStore() {
    defer { cleanUp() }
    ownerToken()
    let cli = harness { _ in Self.page([Self.row(5, agent: "p-1")]) }

    let status = cli.run(store + ["autostart", "stop"])

    #expect(status == 0, "it succeeds: \(cli.standardError)")
    #expect(
      cli.connection.requests.map(\.operation) == ["start.list", "principal.list"],
      "the starts, then the names")
    #expect(cli.connection.requests.last?.token == "tok-owner-0123456789", "the same token")
    #expect(cli.connection.requests.first?.arguments["open"] == .bool(true), "open starts only")
    #expect(cli.connection.requests.first?.token == "tok-owner-0123456789", "the owner's")
    #expect(cli.standardOutput.contains("open starts: 1"), "how many")
    #expect(cli.standardOutput.contains("start 5 of p-1"), "which")
  }

  @Test func test_stop_succeeds_whenTheServiceDoesNotAnswer() {
    defer { cleanUp() }
    ownerToken()
    let cli = harness(answer: Self.unreachable)

    let status = cli.run(store + ["autostart", "stop"])

    #expect(status == 0, "the stop is what was asked: \(cli.standardError)")
    #expect(isStopped, "the file is there")
    #expect(cli.standardOutput.contains("open starts: not known"), "says it could not look")
  }

  @Test func test_stop_withoutAStoreFolder_fails() {
    defer { cleanUp() }
    let cli = harness()

    let status = cli.run(["--store", folder.path + "/none", "autostart", "stop"])

    #expect(status != 0, "nothing was stopped, so it is not success")
    #expect(cli.standardError.contains("none"), "names the folder: \(cli.standardError)")
  }

  @Test(arguments: ["stop", "resume", "status", "log"])
  func test_aFolderWithoutAStore_isRefused_andNothingIsWritten(command: String) throws {
    defer { cleanUp() }
    ownerToken()
    try FileManager.default.removeItem(atPath: folder.path + "/commline.sqlite")
    let cli = harness()

    let status = cli.run(store + ["autostart", command])

    #expect(status != 0, "nothing was done, so it is not success")
    #expect(cli.standardError.contains("no store at \(folder.path)"), "\(cli.standardError)")
    #expect(!isStopped, "no file is written")
    #expect(cli.connection.requests.isEmpty, "nothing is asked")
    #expect(cli.standardOutput.isEmpty, "nothing is claimed: \(cli.standardOutput)")
  }

  // MARK: - What a person reads

  /// 1 800 000 000 s after 1970 is 2027-01-15 08:00 UTC, and the zone of the test is one hour on.
  @Test func test_stop_namesTheAgents_andSaysLocalTime() {
    defer { cleanUp() }
    let cli = namingHarness()

    #expect(cli.run(store + ["autostart", "stop"]) == 0, "\(cli.standardError)")

    #expect(
      cli.standardOutput.contains("start 5 of A/alpha (p-1), reserved 2027-01-15 09:00"),
      "name, id and time: \(cli.standardOutput)")
    #expect(
      cli.standardOutput.contains("start 4 of p-2, reserved"),
      "an agent that is not listed keeps its id: \(cli.standardOutput)")
  }

  @Test func test_log_namesTheAgents() {
    defer { cleanUp() }
    let cli = namingHarness()

    #expect(cli.run(store + ["autostart", "log"]) == 0, "\(cli.standardError)")

    #expect(cli.standardOutput.contains("A/alpha (p-1)\tstarts 1"), "\(cli.standardOutput)")
  }

  @Test func test_withoutTheNames_theIdsStandAlone_andItIsSaid() {
    defer { cleanUp() }
    let cli = namingHarness(namesAnswer: .failure(code: .ownerRequired, message: "no"))

    #expect(cli.run(store + ["autostart", "log"]) == 0, "the log is what was asked")

    #expect(cli.standardOutput.contains("p-1\tstarts 1"), "\(cli.standardOutput)")
    #expect(cli.standardError.contains("names of the agents"), "\(cli.standardError)")
  }

  @Test func test_json_keepsIdsAndAsksNoNames() {
    defer { cleanUp() }
    let cli = namingHarness()

    #expect(cli.run(store + ["autostart", "log", "--json"]) == 0, "\(cli.standardError)")

    #expect(cli.connection.requests.map(\.operation) == ["start.list"], "one request")
    #expect(!cli.standardOutput.contains("alpha"), "\(cli.standardOutput)")
  }

  // MARK: - resume

  @Test func test_resume_removesTheStop_onceTheServiceKnowsTheOwner() {
    defer { cleanUp() }
    ownerToken()
    _ = harness().run(store + ["autostart", "stop"])
    let cli = harness { _ in Self.ownerAnswer }

    let status = cli.run(store + ["autostart", "resume"])

    #expect(status == 0, "it succeeds: \(cli.standardError)")
    #expect(cli.connection.requests.map(\.operation) == ["whoami"], "the token is checked")
    #expect(!isStopped, "the file is gone")
    #expect(cli.run(store + ["autostart", "resume"]) == 0, "also when nothing is stopped")
  }

  @Test func test_resume_keepsTheStop_forAnyoneButTheOwner_andWithoutAService() {
    defer { cleanUp() }
    ownerToken()
    _ = harness().run(store + ["autostart", "stop"])
    let observer = harness { _ in
      .success(.object(["version": .integer(1), "kind": .string("observer")]))
    }

    let refused = observer.run(store + ["autostart", "resume"])
    let silent = harness(answer: Self.unreachable).run(store + ["autostart", "resume"])

    #expect(refused != 0, "the observer may not")
    #expect(silent != 0, "a token nobody checked resumes nothing")
    #expect(isStopped, "still stopped")
  }

  @Test func test_resume_withoutAToken_fails_andReadsNoStandardInput() {
    defer { cleanUp() }
    _ = harness().run(store + ["autostart", "stop"])
    let cli = harness { _ in Self.ownerAnswer }

    let status = cli.run(store + ["autostart", "resume"])

    #expect(status != 0, "no token")
    #expect(cli.connection.requests.isEmpty, "the line on standard input is not used")
    #expect(isStopped, "still stopped")
  }

  // MARK: - status

  @Test func test_status_saysWhetherStopped_sinceWhen_andHowManyAreOpen() {
    defer { cleanUp() }
    ownerToken()
    let cli = harness { _ in Self.page([Self.row(5, agent: "p-1")]) }

    #expect(cli.run(store + ["autostart", "status"]) == 0, "it succeeds")
    #expect(cli.standardOutput.contains("stopped: no\nopen starts: 1"), "\(cli.standardOutput)")

    _ = harness().run(store + ["autostart", "stop"])
    let stoppedAt = timeval(tv_sec: 1_700_000_000, tv_usec: 0)
    var times = [stoppedAt, stoppedAt]
    #expect(utimes(stopFile, &times) == 0, "the time of the stop is set")
    let stopped = harness(answer: Self.unreachable)

    #expect(stopped.run(store + ["autostart", "status"]) == 0, "it succeeds without a service")
    #expect(stopped.standardOutput.contains("stopped: since 2023-11-14 23:13"), "since when")
    #expect(stopped.standardOutput.contains("open starts: not known"), "says it could not look")
  }

  @Test(arguments: ["a refusal", "an answer that is no list"])
  func test_status_saysTheStop_whateverTheServiceAnswers(answered: String) {
    defer { cleanUp() }
    ownerToken()
    _ = harness().run(store + ["autostart", "stop"])
    let answer: @Sendable (WireRequest) throws -> WireResponse = { _ in
      answered == "a refusal"
        ? .failure(code: .ownerRequired, message: "no") : .success(.object([:]))
    }
    let text = harness(answer: answer)
    let json = harness(answer: answer)

    let first = text.run(store + ["autostart", "status"])
    let second = json.run(store + ["autostart", "status", "--json"])

    #expect(first == 0 && second == 0, "the stop is known: \(text.standardError)")
    #expect(text.standardOutput.contains("stopped: since"), "\(text.standardOutput)")
    #expect(text.standardOutput.contains("open starts: not known, "), "\(text.standardOutput)")
    #expect(json.standardOutput.contains(#""open_starts":null"#), "\(json.standardOutput)")
    #expect(json.standardOutput.contains(#""stopped":true"#), "\(json.standardOutput)")
  }

  @Test(arguments: ["stop", "resume", "status", "log"])
  func test_noCall_waitsForEver(command: String) throws {
    defer { cleanUp() }
    ownerToken()
    let cli = harness { request in
      switch request.operation {
      case "whoami": return Self.ownerAnswer
      case "principal.list": return Self.principals
      default: return Self.page([Self.row(5, agent: "p-1")])
      }
    }
    let before = Date()

    #expect(cli.run(store + ["autostart", command]) == 0, "\(cli.standardError)")

    #expect(!cli.connection.requests.isEmpty, "something was asked")
    #expect(cli.connection.deadlines.count == cli.connection.requests.count, "each with an end")
    #expect(
      cli.connection.deadlines.allSatisfy { $0 <= before.addingTimeInterval(60) },
      "soon enough for a person: \(cli.connection.deadlines)")
  }

  @Test func test_status_asJSON_saysOnStandardErrorWhyTheCountIsNotKnown() {
    defer { cleanUp() }
    ownerToken()
    let cli = harness { _ in .failure(code: .ownerRequired, message: "no") }

    #expect(cli.run(store + ["autostart", "status", "--json"]) == 0, "the stop is known")

    #expect(cli.standardError.contains("open starts: not known, "), "\(cli.standardError)")
  }

  @Test func test_status_asJSON_isOneDocument() {
    defer { cleanUp() }
    let cli = harness()

    #expect(cli.run(store + ["autostart", "status", "--json"]) == 0, "\(cli.standardError)")

    #expect(
      cli.standardOutput
        == #"{"agents":[],"open_starts":null,"stopped":false,"stopped_since_ms":null,"version":1}"#
        + "\n", "the whole document")
  }

  // MARK: - log

  private func logHarness() -> CLIHarness {
    ownerToken()
    return harness { request in
      guard request.arguments["after"] == nil else {
        return Self.page([
          Self.row(1, agent: "p-1", warmth: "warm", cents: 100, letters: 2, left: .integer(0))
        ])
      }
      return Self.page(
        [
          Self.row(3, agent: "p-2", cents: 300, outcome: .string("not_posted")),
          Self.row(2, agent: "p-1", cents: 300, letters: 4, left: .integer(3)),
        ], next: 2)
    }
  }

  @Test func test_log_addsUpEveryPagePerAgent() {
    defer { cleanUp() }
    let cli = logHarness()

    let status = cli.run(store + ["autostart", "log"])

    #expect(status == 0, "it succeeds: \(cli.standardError)")
    #expect(cli.connection.requests.count == 3, "both pages, then the names")
    #expect(
      cli.standardOutput.contains(
        "p-1\tstarts 2 (warm 1, cold 1)\tletters 6\tleft 3\testimated 400 cents reserved"),
      "\(cli.standardOutput)")
    #expect(
      cli.standardOutput.contains(
        "p-2\tstarts 1 (warm 0, cold 1)\tletters 1\tleft 0\testimated 0 cents reserved"),
      "a start that was not posted costs nothing: \(cli.standardOutput)")
    #expect(!cli.standardOutput.contains("cost"), "an estimate, not a bill")
  }

  @Test func test_log_asJSON_isOneDocument() {
    defer { cleanUp() }
    let cli = logHarness()

    #expect(cli.run(store + ["autostart", "log", "--json"]) == 0, "\(cli.standardError)")

    #expect(
      cli.standardOutput
        == #"{"agents":[{"agent":"p-1","cold":1,"estimated_cents":400,"letters":6,"#
        + #""letters_left":3,"starts":2,"warm":1},{"agent":"p-2","cold":1,"#
        + #""estimated_cents":0,"letters":1,"letters_left":0,"starts":1,"warm":0}],"#
        + #""version":1}"# + "\n")
  }

  @Test func test_log_endsWhenTheCursorDoesNotMove() {
    defer { cleanUp() }
    ownerToken()
    let cli = harness { _ in Self.page([Self.row(2, agent: "p-1")], next: 2) }

    let status = cli.run(store + ["autostart", "log"])

    #expect(status != 0, "a broken service is not waited on for ever")
    #expect(cli.connection.requests.count == 2, "it stops at the repeat")
  }

  @Test func test_withoutStore_theInstalledStoreIsUsed() {
    defer { cleanUp() }
    let host = FakeHost()
    host.installedStoreFolder = folder.path
    let cli = CLIHarness(host: host, answer: { _ in Self.page([]) })

    let status = cli.run(["autostart", "stop", "--home", "/tmp/cl-home"])

    #expect(status == 0, "it succeeds: \(cli.standardError)")
    #expect(host.installedStoreAsked == ["/tmp/cl-home"], "asked for that home")
    #expect(isStopped, "the file is in the installed store")
  }
}
