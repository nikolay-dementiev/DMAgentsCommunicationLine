import Darwin
import Foundation
import Testing

/// What a `dual` agent goes through when a send is cut short or repeated, from an installed tree.
/// A script in place of the installed `commline` holds a send where the test needs it.
struct OutsideUserDualRecoveryTests {
  @Test func test_aSenderKilledBetweenTheTwoWrites_isFinishedByResend() async throws {
    let user = try await OutsideUser.start(.dual)
    let marker = user.home.appendingPathComponent("held.pid")
    // Never reaches the service: the file entry is written, the commline copy is not.
    try hold(user, "alice", onSend: "echo $$ > m.tmp && /bin/mv m.tmp MARKER; exec /bin/sleep 60")
    let sender = try user.spawn(
      "alice", ["--channel-timeout", "60"] + sendArguments(to: "bob"), input: "body\n")
    try await OutsideUser.wait(for: "the commline send starting") {
      FileManager.default.fileExists(atPath: marker.path)
    }
    #expect(kill(sender.identifier, SIGKILL) == 0, "the sender was still sending")
    try killHeld(marker)
    #expect(await sender.waitForExit(seconds: 10) == SIGKILL, "it ended by the kill")
    #expect(sender.standardOutput.isEmpty, "and reported nothing: \(sender.standardOutput)")

    // The sender printed nothing; the Mail-Id is where an outside user can read it.
    let mailID = try onlyMailID(user)
    #expect(try await user.pendingOnCommline("bob") == [], "nothing reached commline")
    let before = try await user.inbox("bob")
    #expect(before.map { $0["channels"] as? [String] } == [["file"]], "the file copy: \(before)")

    try user.writeSettings("alice")
    let resent = try await user.run("alice", ["resend", mailID])
    #expect(resent.status == 0, "resend: \(resent.out) \(resent.err)")
    #expect(try user.entries(of: mailID) == 1, "the file entry is not written again")
    #expect(try await user.pendingOnCommline("bob").count == 1, "the missing copy")
    try await expectOneItemThenNone(user, mailID)
  }

  /// The window between the file append and the save of its result: the stored record still says
  /// pending, so `resend` asks the file channel again and only the mailbox can stop a second entry.
  @Test func test_aResendWhoseRecordMissedTheFileResult_writesNoSecondEntry() async throws {
    let user = try await OutsideUser.start(.dual)
    let sent = try await user.send("alice", to: "bob", subject: "s", body: "body\n")
    try #require(sent.status == 0, "send: \(sent.out) \(sent.err)")
    let mailID = try onlyMailID(user)
    let path = user.home.appendingPathComponent("state/alice/outbox/\(mailID).json")
    let stored = try JSONSerialization.jsonObject(with: Data(contentsOf: path))
    var record = try #require(stored as? [String: Any], "the record")
    record["results"] = ["file": "pending", "commline": "pending"]
    try JSONSerialization.data(withJSONObject: record).write(to: path)

    let resent = try await user.run("alice", ["resend", mailID])

    #expect(resent.status == 0, "resend: \(resent.out) \(resent.err)")
    #expect(try mailIDs(user) == [mailID], "still one file entry")
    try await expectOneItemThenNone(user, mailID)
  }

  @Test func test_aResendAfterATimeoutThatDelivered_addsNothing() async throws {
    let user = try await OutsideUser.start(.dual)
    // The service takes the message, and the sender never hears of it.
    try hold(
      user, "alice",
      onSend: "REAL \"$@\"; echo $$ > m.tmp && /bin/mv m.tmp MARKER; exec /bin/sleep 60")
    let sent = try await user.send(
      "alice", to: "bob", subject: "s", body: "body\n", options: ["--channel-timeout", "10"])
    #expect(sent.status == 3, "partial: \(sent.out) \(sent.err)")
    try killHeld(user.home.appendingPathComponent("held.pid"))
    let mailID = try #require(try sent.json()["mail_id"] as? String, "a Mail-Id")
    #expect(try await user.pendingOnCommline("bob").count == 1, "it had arrived")

    try user.writeSettings("alice")
    for attempt in ["first", "second"] {
      let resent = try await user.run("alice", ["resend", mailID])
      #expect(resent.status == 0, "\(attempt) resend: \(resent.out) \(resent.err)")
    }
    #expect(try user.entries(of: mailID) == 1, "one file entry")
    #expect(try await user.pendingOnCommline("bob").count == 1, "one commline message")
    try await expectOneItemThenNone(user, mailID)
  }

  @Test func test_aLateResendOfAHandledMessage_isNotShownAgain() async throws {
    let user = try await OutsideUser.start(.dual)
    try hold(user, "alice", onSend: "exit 1")
    let sent = try await user.send("alice", to: "bob", subject: "s", body: "body\n")
    #expect(sent.status == 3, "partial: \(sent.out) \(sent.err)")
    let mailID = try #require(try sent.json()["mail_id"] as? String, "a Mail-Id")
    #expect(try await user.run("bob", ["ack", mailID]).status == 0, "bob handled the file copy")

    try user.writeSettings("alice")
    #expect(try await user.run("alice", ["resend", mailID]).status == 0, "the late resend")
    #expect(try await user.pendingOnCommline("bob").count == 1, "commline has the late copy")
    #expect(try await user.inbox("bob").isEmpty, "it is not new mail")
    #expect(try await user.pendingOnCommline("bob") == [], "and that inbox acknowledged it")
    #expect(try user.entries(of: mailID) == 1, "one file entry")
  }

  @Test func test_aResendAfterTheOutboxWasCleaned_isRefusedAndSendsNothing() async throws {
    let user = try await OutsideUser.start(.dual)
    let sent = try await user.send("alice", to: "bob", subject: "s", body: "body\n")
    let mailID = try #require(try sent.json()["mail_id"] as? String, "a Mail-Id: \(sent.err)")
    #expect(try await user.run("bob", ["ack", mailID]).status == 0, "bob handled it")
    try FileManager.default.removeItem(at: user.home.appendingPathComponent("state/alice/outbox"))

    let resent = try await user.run("alice", ["resend", mailID])
    #expect(resent.status != 0, "refused: \(resent.out)")
    #expect(resent.err.contains("no outbox record"), "and says why: \(resent.err)")
    #expect(try user.entries(of: mailID) == 1, "no second file entry")
    #expect(try await user.pendingOnCommline("bob") == [], "nothing on commline")
    #expect(try await user.inbox("bob").isEmpty, "nothing for bob")
  }

  @Test func test_severalSendersAtOnce_loseDoubleAndMixNothing() async throws {
    let senders = ["alice", "carol", "dave"]
    let user = try await OutsideUser.start(.dual, senders + ["bob"])
    let bodies = senders.flatMap { sender in (1...4).map { "\(sender) message \($0)" } }
    // Every process is started before any is waited for.
    let running = try bodies.map { body in
      let sender = String(body.prefix { $0 != " " })
      let arguments = ["--channel-timeout", "30"] + sendArguments(to: "bob", subject: body)
      return try user.spawn(sender, arguments, input: body + "\n")
    }
    for child in running {
      let done = try await user.finish(child)
      #expect(done.status == 0, "send: \(done.out) \(done.err)")
    }

    let items = try await user.inbox("bob")
    #expect(items.count == bodies.count, "no item is lost or doubled: \(items.count)")
    #expect(Set(items.compactMap { $0["key"] as? String }).count == bodies.count, "distinct keys")
    #expect(try await user.pendingOnCommline("bob").count == bodies.count, "each on commline")
    var seen: [String] = []
    for item in items {
      let key = try #require(item["key"] as? String)
      #expect(item["channels"] as? [String] == ["file", "commline"], "both copies of \(key)")
      #expect(item["conflict"] as? Bool == false, "the copies of \(key) agree")
      let texts = Set(try await copyBodies(user, key))
      #expect(texts.count == 1, "one body under \(key): \(texts)")
      let body = try #require(texts.first)
      seen.append(body)
      #expect(body.hasPrefix("\(item["from"] as? String ?? "?") "), "from its own sender: \(body)")
    }
    #expect(seen.sorted() == bodies.sorted(), "every body arrived once")
    // In the order of the mailbox: the file cursor cannot pass an entry that is not handled.
    for mailID in try mailIDs(user) {
      let ack = try await user.run("bob", ["ack", mailID])
      #expect(ack.status == 0, "ack: \(ack.out) \(ack.err)")
    }
    #expect(try await user.pendingOnCommline("bob") == [], "the ack itself emptied commline")
    #expect(try await user.inbox("bob").isEmpty, "nothing is left")
  }

  // MARK: - Helpers

  private func sendArguments(to peer: String, subject: String = "s") -> [String] {
    ["--json", "send", "--to", peer, "--tag", "T", "--subject", subject, "--body-file", "-"]
  }

  /// Puts a script in place of the `commline` of `name`. On `send` it runs `onSend`, where `REAL`
  /// is the installed program and `MARKER` the file that names the held process.
  private func hold(_ user: OutsideUser, _ name: String, onSend: String) throws {
    let real = user.home.appendingPathComponent(
      "Library/Application Support/commline/bin/commline")
    try #require(FileManager.default.isExecutableFile(atPath: real.path), "installed commline")
    let body =
      onSend
      .replacingOccurrences(of: "REAL", with: "'\(real.path)'")
      .replacingOccurrences(of: "m.tmp", with: "'\(user.home.path)/held.tmp'")
      .replacingOccurrences(of: "MARKER", with: "'\(user.home.path)/held.pid'")
    let script = user.home.appendingPathComponent("held-commline.sh")
    let text = """
      #!/bin/sh
      for word in "$@"; do
        if [ "$word" = send ]; then \(body); fi
      done
      exec '\(real.path)' "$@"

      """
    try Data(text.utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    try user.writeSettings(name, commline: script.path)
  }

  /// Ends the process the script left waiting. It may already be gone with its sender.
  private func killHeld(_ marker: URL) throws {
    let text = try String(contentsOf: marker, encoding: .utf8)
    let pid = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    if kill(pid, SIGKILL) != 0 { #expect(errno == ESRCH, "cannot end the held process \(pid)") }
  }

  /// The Mail-Ids of the mailbox entries, in the order of the file.
  private func mailIDs(_ user: OutsideUser) throws -> [String] {
    try String(contentsOf: user.mailbox, encoding: .utf8).split(separator: "\n")
      .filter { $0.hasPrefix("Mail-Id: ") }.map { String($0.split(separator: " ")[1]) }
  }

  private func onlyMailID(_ user: OutsideUser) throws -> String {
    let found = try mailIDs(user)
    try #require(found.count == 1, "one entry in the mailbox: \(found)")
    return found[0]
  }

  /// The body of each copy of `key`, read in full: a copy without one fails the test.
  private func copyBodies(_ user: OutsideUser, _ key: String) async throws -> [String] {
    let read = try await user.run("bob", ["--json", "read", key])
    try #require(read.status == 0, "read \(key): \(read.status) \(read.out) \(read.err)")
    let copies = try #require(try read.json()["copies"] as? [[String: Any]], "\(read.out)")
    try #require(copies.count == 2, "a copy on each channel: \(copies)")
    return try copies.map {
      try #require($0["body"] as? String, "a body: \($0)").trimmingCharacters(in: .newlines)
    }
  }

  private func expectOneItemThenNone(_ user: OutsideUser, _ mailID: String) async throws {
    let items = try await user.inbox("bob")
    #expect(items.map { $0["key"] as? String } == [mailID], "one item: \(items)")
    #expect(items.first?["channels"] as? [String] == ["file", "commline"], "both copies, merged")
    #expect(try await copyBodies(user, mailID) == ["body", "body"], "the whole body on each")
    let ack = try await user.run("bob", ["ack", mailID])
    #expect(ack.status == 0, "ack: \(ack.out) \(ack.err)")
    #expect(try await user.pendingOnCommline("bob") == [], "the ack itself emptied commline")
    #expect(try await user.inbox("bob").isEmpty, "nothing is left")
  }
}
