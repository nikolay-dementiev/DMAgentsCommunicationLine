import AgentMailCommlineChannel
import AgentMailApplication
import AgentMailDomain
import Foundation
import Testing

private final class ScriptedRunner: ProcessRunner, @unchecked Sendable {
  struct Reply {
    var status: Int32 = 0
    var stdout = ""
    var stderr = ""
    var timedOut = false
    var truncated = false
  }
  private let lock = NSLock()
  private var replies: [Reply]
  private(set) var specs: [ProcessSpec] = []
  private(set) var bodyFileContents: [String] = []
  private(set) var bodyFilePaths: [String] = []

  init(_ replies: [Reply]) { self.replies = replies }

  func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
    record(spec)
  }

  private func record(_ spec: ProcessSpec) -> ProcessResult {
    lock.withLock {
      specs.append(spec)
      if let at = spec.arguments.firstIndex(of: "--body-file"), at + 1 < spec.arguments.count {
        let path = spec.arguments[at + 1]
        bodyFilePaths.append(path)
        bodyFileContents.append(
          (try? String(contentsOfFile: path, encoding: .utf8)) ?? "<unreadable>")
      }
      let reply = replies.isEmpty ? Reply() : replies.removeFirst()
      return ProcessResult(
        status: reply.status, stdout: Data(reply.stdout.utf8), stderr: Data(reply.stderr.utf8),
        timedOut: reply.timedOut, truncated: reply.truncated)
    }
  }
}

private let config = AgentSettings.CommlineChannel(
  binary: "/opt/commline", store: "/var/store", principalID: "pid-me",
  tokenFile: "/nonexistent/me.token")
private let bobPeer = Peer(name: "bob", role: "BETA", principalID: "pid-bob", mode: .commline)
private let idX = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
private let base = ["--store", "/var/store", "--token-file", "/nonexistent/me.token", "--json"]

private func channel(_ runner: ScriptedRunner) -> CommlineChannel {
  CommlineChannel(config: config, peers: [bobPeer], runner: runner, timeout: .seconds(5))
}

private func page(_ entries: [String], next: Int?) -> ScriptedRunner.Reply {
  .init(
    stdout:
      "{\"version\":1,\"entries\":[\(entries.joined(separator: ","))],\"next\":\(next.map(String.init) ?? "null")}"
  )
}

private func entry(
  _ id: String, _ mailID: String, sender: String = "pid-bob", subject: String = "[INFO] hello"
) -> String {
  "{\"id\":\"\(id)\",\"mail_id\":\"\(mailID)\",\"sender\":\"\(sender)\",\"subject\":\"\(subject)\",\"created_at_ms\":1700000000000}"
}

@Suite struct CommlineChannelArgvTests {
  /// The exit status says whether commline did it; an output left open does not undo that.
  @Test func aCutAnswerDoesNotOverrideTheExitStatus() async throws {
    let done = ScriptedRunner.Reply(status: 0, truncated: true)
    let outcome = try await channel(ScriptedRunner([done])).deliver(
      OutgoingMail(mailID: idX, tag: "T", subject: "s", body: "b", route: .commline),
      to: bobPeer)
    #expect(outcome == .delivered, "sent")

    let waited = try await channel(ScriptedRunner([done])).wait(timeout: .seconds(1))
    #expect(waited == .mail, "mail is waiting")

    let down = ScriptedRunner.Reply(status: 3, truncated: true)
    await #expect("a stopped service is tried again") {
      _ = try await channel(ScriptedRunner([down])).wait(timeout: .seconds(1))
    } throws: { error in
      if case WaitFailure.unreachable = error { return true }
      return false
    }
    await #expect(throws: ChannelError.self, "a cut list is still not a list") {
      _ = try await channel(ScriptedRunner([done])).pending()
    }
  }

  @Test func aPageLimitReturnsWhatThosePagesHeld() async throws {
    let runner = ScriptedRunner([page([entry("m1", idX)], next: 7)])
    let channel = CommlineChannel(
      config: config, peers: [bobPeer], runner: runner, timeout: .seconds(5), pageLimit: 1)

    let copies = try await channel.pending()

    #expect(copies.count == 1 && runner.specs.count == 1, "one page, no error: \(copies)")
  }

  private let mail = OutgoingMail(
    mailID: idX, tag: "INFO", subject: "Hello", body: "line1\nline2", route: .dual)

  @Test func anAnswerThatWasCutSaysSo() async throws {
    let runner = ScriptedRunner([.init(stdout: "{\"version\":1,\"entr", truncated: true)])

    do {
      _ = try await channel(runner).pending()
      Issue.record("a cut answer was accepted")
    } catch {
      #expect("\(error)".contains("longer than"), "the cause is named: \(error)")
    }
  }

  @Test func sendUsesTheDocumentedCommandWithMailIDAndABodyFile() async throws {
    let runner = ScriptedRunner([
      .init(stdout: "{\"version\":1,\"id\":\"m1\",\"mail_id\":\"\(idX)\"}")
    ])
    let result = try await channel(runner).deliver(mail, to: bobPeer)
    #expect(result == .delivered, "exit 0 is delivered")
    let spec = try #require(runner.specs.first, "one process was run")
    #expect(spec.executable == "/opt/commline", "the configured binary")
    let path = try #require(runner.bodyFilePaths.first, "a body file was passed")
    #expect(
      spec.arguments == base + [
        "send", "--to", "pid-bob", "--subject", "[INFO] Hello", "--body-file", path, "--mail-id",
        idX,
      ],
      "exact argv: the Mail-Id travels as --mail-id, never in the body")
    #expect(
      runner.bodyFileContents.first == "line1\nline2", "the file held the body during the call")
    #expect(!FileManager.default.fileExists(atPath: path), "the temporary body file is removed")
    #expect(
      spec.environment["HOME"] != nil || spec.environment.isEmpty == false,
      "a fixed environment is given")
  }

  @Test func theTokenFileIsPassedAsAPathAndNeverOpened() async throws {
    let runner = ScriptedRunner([.init(stdout: "{}")])
    _ = try await channel(runner).deliver(mail, to: bobPeer)
    let joined = runner.specs.flatMap(\.arguments).joined(separator: " ")
    #expect(joined.contains("--token-file /nonexistent/me.token"), "only the path is passed")
    #expect(
      !FileManager.default.fileExists(atPath: "/nonexistent/me.token"),
      "the adapter never needed the file")
  }

  @Test func aDuplicateMailIDCountsAsDelivered() async throws {
    let json = ScriptedRunner([
      .init(status: 7, stderr: "{\"error\":{\"code\":\"duplicate_mail_id\",\"message\":\"x\"}}")
    ])
    #expect(
      try await channel(json).deliver(mail, to: bobPeer) == .alreadyThere, "JSON error document")
    let text = ScriptedRunner([
      .init(status: 7, stderr: "commline: duplicate_mail_id: already used\n")
    ])
    #expect(
      try await channel(text).deliver(mail, to: bobPeer) == .alreadyThere, "plain text error line")
  }

  @Test func otherFailuresAreChannelFaultsWithAReadableReason() async {
    let cases: [(ScriptedRunner.Reply, String)] = [
      (.init(status: 3, stderr: "commline: service_unreachable: no\n"), "unreachable"),
      (.init(status: 4, stderr: "commline: token_revoked: no\n"), "authentication"),
      (.init(status: 7, stderr: "commline: invalid_name: no\n"), "invalid_name"),
      (.init(status: 9, timedOut: true), "timed out"),
    ]
    for (reply, expected) in cases {
      do {
        _ = try await channel(ScriptedRunner([reply])).deliver(mail, to: bobPeer)
        Issue.record("expected a failure for exit \(reply.status)")
      } catch {
        #expect(
          "\(error)".contains(expected),
          "exit \(reply.status) is described as \(expected): \(error)")
      }
    }
  }

  @Test func aPeerWithoutAPrincipalIsRefused() async {
    let noID = Peer(name: "c", role: "R", principalID: nil, mode: .commline)
    await #expect(throws: ChannelError.self, "no principal id, no commline identity") {
      _ = try await channel(ScriptedRunner([])).deliver(mail, to: noID)
    }
  }

  @Test func pendingPagesWithAfterUntilNextIsNull() async throws {
    let runner = ScriptedRunner([
      page([entry("m1", idX)], next: 7),
      page(
        [
          entry(
            "m2", "dddddddd-dddd-4ddd-8ddd-dddddddddddd", sender: "pid-unknown", subject: "no tag")
        ], next: nil),
    ])
    let copies = try await channel(runner).pending()
    try #require(copies.count == 2, "two pages, one entry each")
    #expect(runner.specs[0].arguments == base + ["inbox"], "first page has no cursor")
    #expect(
      runner.specs[1].arguments == base + ["inbox", "--after", "7"],
      "second page follows the cursor")
    #expect(
      copies[0].key == ItemKey(mailID: idX, sender: "bob") && copies[0].reference == "m1",
      "key by Mail-Id, reference is the message id")
    #expect(
      copies[0].from == "bob" && copies[0].fromResolved, "the sender principal resolves to the peer"
    )
    #expect(
      copies[0].tag == "INFO" && copies[0].subject == "hello", "the [TAG] prefix is split off")
    #expect(
      copies[0].receivedMs == 1_700_000_000_000 && copies[0].channel == .commline,
      "time and channel")
    #expect(
      copies[1].from == "pid-unknown" && !copies[1].fromResolved, "an unknown sender stays raw")
    #expect(copies[1].tag == "" && copies[1].subject == "no tag", "no prefix means no tag")
  }

  @Test func aCursorThatDoesNotAdvanceIsAFault() async {
    let runner = ScriptedRunner([
      page([entry("m1", idX)], next: 7), page([entry("m2", idX)], next: 7),
    ])
    await #expect(throws: ChannelError.self, "a stuck cursor must not loop forever") {
      _ = try await channel(runner).pending()
    }
  }

  @Test func readCopyFillsTheBody() async throws {
    let runner = ScriptedRunner([
      .init(
        stdout:
          "{\"version\":1,\"id\":\"m1\",\"mail_id\":\"\(idX)\",\"sender\":\"pid-bob\",\"family\":\"f\",\"recipients\":[\"pid-me\"],\"subject\":\"[INFO] hello\",\"body\":\"the body\",\"created_at_ms\":1}"
      )
    ])
    let base0 = ChannelCopy(
      channel: .commline, key: ItemKey(mailID: idX), reference: "m1", from: "bob",
      fromResolved: true, tag: "INFO", subject: "hello", receivedMs: 1, body: nil, parsed: true)
    let filled = try await channel(runner).readCopy(base0)
    #expect(filled.body == "the body", "the body from the read document")
    #expect(runner.specs.first?.arguments == base + ["read", "m1"], "read by message id")
  }

  @Test func acknowledgeTouchesOnlyHandledCopiesAndTriesAllBeforeFailing() async throws {
    let runner = ScriptedRunner([
      page(
        [
          entry("m1", idX), entry("m2", "dddddddd-dddd-4ddd-8ddd-dddddddddddd"),
          entry("m3", "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"),
        ], next: nil),
      .init(status: 3, stderr: "commline: service_unreachable: x\n"),
      .init(),
    ])
    let snapshot = LedgerSnapshot(handled: [
      "mid:\(idX)", "mid:eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
    ])
    let result = await Task { try await channel(runner).acknowledge(handled: snapshot) }.result
    try #require(
      runner.specs.count == 3, "inbox plus two acknowledgements, none skipped after a failure")
    #expect(
      runner.specs.map { $0.arguments.dropFirst(5).first } == [
        "inbox", "acknowledge", "acknowledge",
      ], "m2 is not handled and is left alone")
    #expect(
      runner.specs[1].arguments.last == "m1" && runner.specs[2].arguments.last == "m3",
      "by message id")
    if case .success = result { Issue.record("a failed acknowledgement must surface") }
  }

  @Test func probeReadsOnePageAndSurfacesFailure() async throws {
    let ok = ScriptedRunner([page([], next: nil)])
    try await channel(ok).probe()
    #expect(ok.specs.count == 1, "one request")
    await #expect(throws: ChannelError.self, "an unreachable service is a probe failure") {
      try await channel(
        ScriptedRunner([.init(status: 3, stderr: "commline: service_unreachable: x\n")])
      ).probe()
    }
  }

  @Test func anAnswerWithoutEntriesIsAFailureNotAnEmptyInbox() async throws {
    let runner = ScriptedRunner([.init(stdout: "{\"version\":1,\"next\":null}")])
    await #expect(throws: ChannelError.self, "a missing entries field must not read as no mail") {
      _ = try await channel(runner).pending()
    }
  }

  @Test func anEntryThatLacksAFieldIsAFailureNotASkippedMessage() async throws {
    let broken = "{\"id\":\"m9\",\"mail_id\":\"\(idX)\",\"subject\":\"[INFO] x\"}"
    let runner = ScriptedRunner([page([entry("m1", idX), broken], next: nil)])
    await #expect(throws: ChannelError.self, "an entry that cannot be read is reported") {
      _ = try await channel(runner).pending()
    }
  }

  @Test func aNextThatIsNotAnIntegerIsAFailureNotTheEndOfTheList() async throws {
    let runner = ScriptedRunner([
      .init(stdout: "{\"version\":1,\"entries\":[],\"next\":\"seven\"}")
    ])
    await #expect(throws: ChannelError.self, "a malformed paging cursor is reported") {
      _ = try await channel(runner).pending()
    }
  }
}
