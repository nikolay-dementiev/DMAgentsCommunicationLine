import AgentMailApplication
import AgentMailCLI
import AgentMailDomain
import Foundation
import Testing

private let id1 = "11111111-1111-4111-8111-111111111111"

private func object(_ text: String) throws -> [String: Any] {
  let line = text.trimmingCharacters(in: .newlines)
  try #require(!line.contains("\n"), "a JSON document is one line")
  return try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
}

private func keys(_ dictionary: [String: Any]?) -> Set<String> {
  Set(dictionary?.keys.map { $0 } ?? [])
}

private func copy(
  _ channel: ChannelID, key: ItemKey = ItemKey(mailID: id1), from: String = "alice",
  body: String? = nil, parsed: Bool = true
) -> ChannelCopy {
  ChannelCopy(
    channel: channel, key: key, reference: "r", from: from, fromResolved: true, tag: "INFO",
    subject: "Hello", receivedMs: 1_000, body: body, parsed: parsed)
}

private let degraded = [Degradation(channel: .commline, reason: "unreachable (exit 3)")]

@Suite struct RendererTests {
  // MARK: - send

  private func sendReport() -> SendReport {
    SendReport(results: [
      ChannelResult(channel: .file, role: .route, outcome: .delivered),
      ChannelResult(channel: .commline, role: .route, outcome: .failed("down")),
    ])
  }

  @Test func sendText() {
    let out = Renderers.send(
      mailID: id1, to: "bob", route: .dual, report: sendReport(), json: false)
    #expect(
      out.stdout == "sent \(id1) to bob route dual\n  file delivered\n  commline failed: down\n",
      "one line per channel: \(out.stdout)")
    #expect(out.stderr.isEmpty, "nothing on stderr")
  }

  @Test func sendTextMarksAFailoverCopy() {
    let report = SendReport(results: [
      ChannelResult(channel: .commline, role: .route, outcome: .failed("down")),
      ChannelResult(channel: .file, role: .failover, outcome: .delivered),
    ])
    let out = Renderers.send(mailID: id1, to: "bob", route: .commline, report: report, json: false)
    #expect(
      out.stdout.contains("  file delivered (failover)\n"), "failover is named: \(out.stdout)")
  }

  @Test func sendJSON() throws {
    let out = Renderers.send(mailID: id1, to: "bob", route: .dual, report: sendReport(), json: true)
    let document = try object(out.stdout)
    #expect(
      keys(document) == ["version", "mail_id", "to", "route", "outcome", "results", "degraded"],
      "keys: \(keys(document).sorted())")
    #expect(document["version"] as? Int == 1, "version 1")
    #expect(document["outcome"] as? String == "partial", "the outcome word")
    let results = try #require(document["results"] as? [[String: Any]], "results is an array")
    #expect(keys(results.first) == ["channel", "role", "outcome", "detail"], "result keys")
    #expect(results.last?["outcome"] as? String == "failed", "failed spelled out")
    #expect(results.last?["detail"] as? String == "down", "the reason")
    #expect(out.stderr.isEmpty, "JSON mode prints no plain lines")
  }

  @Test func resultOutcomesUseTheDocumentedWords() throws {
    let report = SendReport(results: [
      ChannelResult(channel: .file, role: .route, outcome: .alreadyThere),
      ChannelResult(channel: .commline, role: .route, outcome: .skipped("not configured")),
    ])
    let document = try object(
      Renderers.send(mailID: id1, to: "bob", route: .dual, report: report, json: true).stdout)
    let words = (document["results"] as? [[String: Any]])?.compactMap { $0["outcome"] as? String }
    #expect(words == ["already_there", "skipped"], "documented outcome words: \(words ?? [])")
  }

  // MARK: - inbox

  private func inboxReport() -> InboxReport {
    let item = MergedItem(
      key: ItemKey(mailID: id1), copies: [copy(.file), copy(.commline)], conflict: true)
    return InboxReport(items: [item], degraded: degraded, unreachable: false)
  }

  @Test func inboxTextIsOneTabSeparatedLinePerItemAndDegradationGoesToStderr() {
    let out = Renderers.inbox(inboxReport(), json: false)
    #expect(
      out.stdout == "\(id1)\talice\tINFO\tHello\tfile,commline\tyes\tconflict\n",
      "line: \(out.stdout.debugDescription)")
    #expect(
      out.stderr == "agent-mail: degraded: commline: unreachable (exit 3)\n",
      "degraded line: \(out.stderr)")
  }

  @Test func inboxFlagsDashWhenNothingIsWrong() {
    let item = MergedItem(key: ItemKey(mailID: id1), copies: [copy(.file)], conflict: false)
    let out = Renderers.inbox(
      InboxReport(items: [item], degraded: [], unreachable: false), json: false)
    #expect(
      out.stdout.hasSuffix("\tfile\tno\t-\n"), "unverified file item, no flags: \(out.stdout)")
  }

  @Test func inboxJSON() throws {
    let out = Renderers.inbox(inboxReport(), json: true)
    let document = try object(out.stdout)
    #expect(keys(document) == ["version", "items", "degraded"], "keys: \(keys(document).sorted())")
    let items = try #require(document["items"] as? [[String: Any]], "items array")
    #expect(
      keys(items.first) == [
        "key", "mail_id", "from", "tag", "subject", "channels", "verified", "conflict", "unparsed",
        "received_ms",
      ], "item keys: \(keys(items.first).sorted())")
    #expect(items.first?["mail_id"] as? String == id1, "the Mail-Id")
    #expect(items.first?["channels"] as? [String] == ["file", "commline"], "channels")
    #expect(items.first?["verified"] as? Bool == true, "a commline copy verifies the sender")
    #expect(items.first?["received_ms"] as? Int == 1_000, "instant in ms")
    let lines = document["degraded"] as? [[String: Any]]
    #expect(keys(lines?.first) == ["channel", "reason"], "degraded keys")
    #expect(lines?.first?["channel"] as? String == "commline", "degraded channel")
    #expect(out.stderr.isEmpty, "nothing on stderr")
  }

  @Test func aPositionalItemHasNoMailID() throws {
    let key = ItemKey(filePosition: 12, headerHash: "abcd1234")
    let item = MergedItem(key: key, copies: [copy(.file, key: key)], conflict: false)
    let document = try object(
      Renderers.inbox(InboxReport(items: [item], degraded: [], unreachable: false), json: true)
        .stdout)
    let first = (document["items"] as? [[String: Any]])?.first
    #expect(first?["key"] as? String == "file:12:abcd1234", "the positional key")
    #expect(first?["mail_id"] is NSNull, "no Mail-Id for an entry without one")
  }

  // MARK: - read

  private func readReport() -> ReadReport {
    let item = MergedItem(
      key: ItemKey(mailID: id1),
      copies: [copy(.file, body: "file body"), copy(.commline, body: "other body")], conflict: true)
    return ReadReport(item: item, degraded: [])
  }

  @Test func readTextShowsHeadersAndEachCopyOnAConflict() {
    let out = Renderers.read(readReport(), json: false).stdout
    #expect(
      out.hasPrefix("Key: \(id1)\nFrom: alice\nTag: INFO\nSubject: Hello\n"), "headers: \(out)")
    #expect(out.contains("Channels: file, commline\nVerified: yes\n\n"), "channels and verified")
    #expect(out.contains("warning: copies differ"), "the conflict is flagged")
    #expect(
      out.contains("--- copy on file ---\nfile body\n")
        && out.contains("--- copy on commline ---\nother body"),
      "both bodies: \(out)")
  }

  @Test func readTextWithoutConflictPrintsTheBodyOnce() {
    let item = MergedItem(
      key: ItemKey(mailID: id1), copies: [copy(.file, body: "only body")], conflict: false)
    let out = Renderers.read(ReadReport(item: item, degraded: []), json: false).stdout
    #expect(out.hasSuffix("\n\nonly body\n"), "blank line, body, newline: \(out.debugDescription)")
    #expect(!out.contains("---") && !out.contains("warning"), "no conflict markup")
  }

  @Test func readJSON() throws {
    let document = try object(Renderers.read(readReport(), json: true).stdout)
    #expect(
      keys(document) == ["version", "key", "mail_id", "conflict", "copies", "degraded"],
      "keys: \(keys(document).sorted())")
    let copies = try #require(document["copies"] as? [[String: Any]], "copies array")
    #expect(
      keys(copies.first) == ["channel", "from", "tag", "subject", "body", "verified"],
      "copy keys: \(keys(copies.first).sorted())")
    #expect(copies.map { $0["body"] as? String } == ["file body", "other body"], "bodies")
    #expect(copies.map { $0["verified"] as? Bool } == [false, true], "verified per copy")
  }

  // MARK: - ack

  private func ackReport() -> AckReport {
    AckReport(
      key: ItemKey(mailID: id1), alreadyHandled: false, acknowledged: [.file],
      degraded: degraded)
  }

  @Test func ackText() {
    let out = Renderers.ack(ackReport(), json: false)
    #expect(
      out.stdout
        == "acknowledged \(id1)\n  file ok\n  commline failed: unreachable (exit 3) (retried on the next call)\n",
      "text: \(out.stdout)")
  }

  @Test func ackJSON() throws {
    let document = try object(Renderers.ack(ackReport(), json: true).stdout)
    #expect(
      keys(document) == ["version", "key", "ledger", "copies", "degraded"],
      "keys: \(keys(document).sorted())")
    #expect(document["ledger"] as? String == "recorded", "first time is recorded")
    let copies = document["copies"] as? [[String: Any]]
    #expect(keys(copies?.first) == ["channel", "outcome", "detail"], "copy keys")
    #expect(copies?.map { $0["outcome"] as? String } == ["ok", "failed"], "ok then failed")
    let again = AckReport(
      key: ItemKey(mailID: id1), alreadyHandled: true, acknowledged: [.file, .commline],
      degraded: [])
    #expect(
      try object(Renderers.ack(again, json: true).stdout)["ledger"] as? String == "already",
      "a repeat says already")
  }

  // MARK: - status

  private func statusView() -> StatusView {
    StatusView(
      agent: "alice", family: "fam", mode: .dual, settingsSource: "cache",
      fallbackReason: "script exited 1",
      channels: [
        ChannelStatus(id: .file, healthy: true, detail: nil, unhandled: 2),
        ChannelStatus(id: .commline, healthy: false, detail: "unreachable (exit 3)", unhandled: 0),
      ], waiterRunning: true, ledgerUnreadableLines: 0, degraded: degraded)
  }

  @Test func statusText() {
    let out = Renderers.status(statusView(), json: false)
    #expect(
      out.stdout
        == """
        agent alice family fam mode dual settings cache script exited 1
        channel file ok unhandled 2
        channel commline degraded unhandled 0 unreachable (exit 3)
        waiter running
        ledger ok

        """, "text: \(out.stdout)")
  }

  @Test func statusJSON() throws {
    let document = try object(Renderers.status(statusView(), json: true).stdout)
    #expect(
      keys(document) == [
        "version", "agent", "family", "mode", "settings", "channels", "waiter", "ledger",
        "degraded",
      ], "keys: \(keys(document).sorted())")
    #expect(
      keys(document["settings"] as? [String: Any]) == ["source", "fallback_reason"], "settings keys"
    )
    let channels = document["channels"] as? [[String: Any]]
    #expect(keys(channels?.first) == ["id", "health", "detail", "unhandled"], "channel keys")
    #expect(channels?.map { $0["health"] as? String } == ["ok", "degraded"], "health words")
    #expect((document["waiter"] as? [String: Any])?["running"] as? Bool == true, "waiter running")
    #expect(
      (document["ledger"] as? [String: Any])?["unreadable_lines"] as? Int == 0, "ledger lines")
  }

  // MARK: - wait

  @Test func waitTextAndJSONForMail() throws {
    let item = MergedItem(key: ItemKey(mailID: id1), copies: [copy(.file)], conflict: false)
    let text = Renderers.wait(.mail(item), agent: "alice", json: false)
    #expect(text.stdout == "MAIL for alice: \(id1) from alice: Hello\n", "text: \(text.stdout)")
    let document = try object(Renderers.wait(.mail(item), agent: "alice", json: true).stdout)
    #expect(
      keys(document) == ["version", "outcome", "key", "channel", "detail", "degraded"], "keys")
    #expect(document["outcome"] as? String == "mail", "mail outcome")
    #expect(document["key"] as? String == id1, "the key")
  }

  @Test func waitTextAndJSONForAChannelFailure() throws {
    let outcome = WaitOutcome.channelFailure(.commline, "authentication refused (exit 4)")
    let text = Renderers.wait(outcome, agent: "alice", json: false)
    #expect(
      text.stdout == "CHANNEL commline failed: authentication refused (exit 4)\n",
      "text: \(text.stdout)")
    let document = try object(Renderers.wait(outcome, agent: "alice", json: true).stdout)
    #expect(document["outcome"] as? String == "channel_failure", "failure outcome")
    #expect(document["channel"] as? String == "commline", "the channel")
    #expect(document["key"] is NSNull, "no key on a failure")
  }

  @Test func waitJSONCarriesTheSettingsFallbackNotice() throws {
    let notice = Degradation(channel: nil, reason: "settings: script failed, using cached channels")
    let document = try object(
      Renderers.wait(.alreadyWaiting, agent: "alice", json: true, degraded: [notice]).stdout)
    let entries = document["degraded"] as? [[String: Any]]
    #expect(entries?.count == 1, "one notice")
    #expect(
      entries?.first?["reason"] as? String == "settings: script failed, using cached channels",
      "the reason is carried")
  }

  // MARK: - failure

  @Test func aFailureIsOneLineOfTextOrOneErrorDocument() throws {
    let text = Renderers.failure(code: "usage", message: "--as is required", json: false)
    #expect(text.stderr == "agent-mail: --as is required\n" && text.stdout.isEmpty, "text form")
    let json = Renderers.failure(code: "usage", message: "--as is required", json: true)
    #expect(json.stdout.isEmpty, "nothing on stdout in JSON mode")
    let document = try object(json.stderr)
    #expect(keys(document) == ["error"], "the error document has only `error`")
    let error = document["error"] as? [String: Any]
    #expect(
      error?["code"] as? String == "usage" && error?["message"] as? String == "--as is required",
      "code and message")
  }
}
