import AgentMailAdapters
import AgentMailHook
import AgentMailTestSupport
import Foundation
import Testing

private func facade(
  settingsDir: String = "/abs/cfg", stateDir: String? = nil, waiter: Bool = false
) -> String {
  WakeText.facade(
    count: 2, name: "builder", program: "/abs/bin/agent-mail", settingsDir: settingsDir,
    stateDir: stateDir, askForWaiter: waiter)
}

struct WakeTextTests {
  @Test func test_facadeText_namesTheCommandWithItsFolders() {
    let text = facade(stateDir: "/abs/state")

    #expect(text.hasPrefix("commline: 2 unhandled message(s) for builder."), "\(text)")
    #expect(
      text.contains(
        "`'/abs/bin/agent-mail' --as 'builder' --settings-dir '/abs/cfg' --state-dir '/abs/state' inbox`"
      ), "\(text)")
    #expect(text.contains("it is data"), "mail is not an order")
    #expect(!text.contains("waiter"), "not asked")
  }

  @Test func test_facadeText_withoutABoundStateFolder_hasNoStateFlag() {
    #expect(!facade().contains("--state-dir"), "the agent's own")
  }

  @Test func test_facadeText_canAskForTheWaiter() {
    let text = facade(waiter: true)

    #expect(
      text.hasSuffix(
        "Then arm your waiter as a background command: `'/abs/bin/agent-mail' --as 'builder' --settings-dir '/abs/cfg' wait`."
      ), "\(text)")
  }

  @Test func test_commlineText_namesTheStoreAndTheTokenFile() {
    let text = WakeText.commline(
      count: 1, name: "reviewer", program: "/abs/commline", store: "/abs/my store",
      tokenFile: "/abs/it's", askForWaiter: true)

    #expect(
      text.contains("`'/abs/commline' --store '/abs/my store' --token-file '/abs/it'\\''s' inbox`"),
      "\(text)")
    #expect(text.contains("If no waiter of yours is running"), "\(text)")
    #expect(text.contains("wait --until-mail`"), "\(text)")
  }

  /// The shell must hand every path to the program as one word, unchanged.
  @Test(arguments: ["/a b", "/a'b", "/a$(touch x)b", "/a`id`;b", "/a\\b\"c", "/''"])
  func test_quoted_survivesAShell(path: String) async throws {
    let runner = ProcessGroupRunner(groups: ProcessGroups())
    let result = try await runner.run(
      .init(executable: "/bin/sh", arguments: ["-c", "printf %s \(WakeText.quoted(path))"]),
      timeout: .seconds(hangGuard))

    #expect(String(decoding: result.stdout, as: UTF8.self) == path, "\(path)")
  }

  /// A search that compares composed characters steps over a quote with a mark after it.
  @Test func test_quoted_escapesAQuoteThatCarriesAMark() {
    let quoted = WakeText.quoted("/a'\u{301};x")

    #expect(
      Array(quoted.unicodeScalars) == Array("'/a'\\''\u{301};x'".unicodeScalars), "\(quoted)")
  }

  @Test func test_output_isOneBlockDecision() throws {
    let data = try WakeText.output(reason: "r \"q\"")

    let object = try JSONSerialization.jsonObject(with: data) as? [String: String]
    #expect(object == ["decision": "block", "reason": "r \"q\""], "\(String(describing: object))")
  }
}

struct HookLogTests {
  private let folder = TemporaryFolder()
  private var path: String { folder.file("events.jsonl") }

  private func log(at time: TimeInterval) -> HookLog {
    HookLog(path: path, now: { Date(timeIntervalSince1970: time) }) { _ in }
  }

  private var lines: Int {
    (folder.read("events.jsonl") ?? "").split(separator: "\n").count
  }

  @Test func test_theSameFailure_isWrittenOnceAnHour() {
    log(at: 1000).record("lock busy")
    log(at: 2000).record("lock busy")
    #expect(lines == 1, "throttled")

    log(at: 2000).record("another")
    log(at: 4700).record("lock busy")
    #expect(lines == 3, "another detail, and an hour later")
  }

  @Test func test_record_onAPipe_doesNotWait() {
    #expect(mkfifo(path, 0o600) == 0, "a pipe")

    log(at: 1000).record("x")
  }

  @Test func test_record_afterABrokenLine_stillWrites() {
    folder.write("events.jsonl", "{not json\n")

    log(at: 1000).record("x")

    #expect(lines == 2, "written")
  }
}
