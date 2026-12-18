import AgentMailTestSupport
import Foundation
import Testing

private let realHome = FileManager.default.homeDirectoryForCurrentUser.path

@Suite(.serialized, .timeLimit(.minutes(10))) struct EndToEndTests {
  @Test func statusReportsBothChannelsOkAndNoWaiter() async throws {
    let world = try await World()
    let text = try await world.run(["--as", "alice", "status"])
    #expect(text.status == 0, "exit 0: \(text.stderr)")
    #expect(
      text.stdout.hasPrefix("agent alice family fam mode dual settings script\n"),
      "first line: \(text.stdout)")
    #expect(text.stdout.contains("channel file ok unhandled 0\n"), "file ok")
    #expect(text.stdout.contains("channel commline ok unhandled 0\n"), "commline ok")
    #expect(
      text.stdout.contains("waiter not running\n") && text.stdout.contains("ledger ok\n"),
      "waiter and ledger")
    let document = try await world.run(["--as", "alice", "--json", "status"]).json()
    #expect(
      document["version"] as? Int == 1 && document["agent"] as? String == "alice", "json document")
  }

  @Test func aStatusRunLeavesAnEventThatNamesTheSettingsSource() async throws {
    let world = try await World()
    let status = try await world.run(["--as", "alice", "status"])
    #expect(status.status == 0, "status exit 0: \(status.stderr)")
    let lines = (world.folder.read("state/alice/events.jsonl") ?? "").split(separator: "\n")
    let events = lines.compactMap {
      (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
    }
    let run = events.first { $0["kind"] as? String == "status_run" }
    #expect(run != nil, "a status run is recorded for the switch kit's proof")
    #expect(run?["op"] as? String == "status", "by the status operation")
    #expect(
      run?["detail"] as? String == "mode=dual source=script", "with the source of the settings")
  }

  @Test func theWholeFlowSendInboxReadAckOverBothChannels() async throws {
    let world = try await World()
    let sent = try await world.run(
      [
        "--as", "alice", "--json", "send", "--to", "bob", "--tag", "INFO", "--subject", "Hello",
        "--body-file", "-",
      ], stdin: "first line\n\nthird line\n")
    #expect(sent.status == 0, "send exit 0: \(sent.stderr)")
    let sentDocument = try sent.json()
    let mailID = try #require(sentDocument["mail_id"] as? String, "a Mail-Id is reported")
    #expect(sentDocument["outcome"] as? String == "delivered", "delivered on both channels")

    let inbox = try await world.run(["--as", "bob", "--json", "inbox"])
    #expect(inbox.status == 0, "inbox exit 0: \(inbox.stderr)")
    let items = try #require(try inbox.json()["items"] as? [[String: Any]], "items")
    #expect(
      items.count == 1 && items.first?["key"] as? String == mailID, "one item keyed by Mail-Id")
    #expect(items.first?["channels"] as? [String] == ["file", "commline"], "both copies merged")
    #expect(items.first?["from"] as? String == "alice", "sender resolved")

    let read = try await world.run(["--as", "bob", "--json", "read", mailID])
    let copies = try #require(try read.json()["copies"] as? [[String: Any]], "copies")
    #expect(
      copies.compactMap { $0["body"] as? String }.map {
        $0.trimmingCharacters(in: .whitespacesAndNewlines)
      }
        == ["first line\n\nthird line", "first line\n\nthird line"],
      "the exact body on both channels")

    let ack = try await world.run(["--as", "bob", "ack", mailID])
    #expect(ack.status == 0, "ack exit 0: \(ack.stderr)")
    let again = try await world.run(["--as", "bob", "--json", "inbox"])
    #expect((try again.json()["items"] as? [[String: Any]])?.isEmpty == true, "nothing left")
    #expect(
      try await world.service.run(["inbox"], as: world.bob).stdout.contains(mailID) == false,
      "commline is empty")
    #expect(
      FileManager.default.fileExists(atPath: world.folder.file("box/BETA.seen")), "the cursor moved"
    )
  }

  @Test func aMailboxThatDoesNotExistIsAFaultOfTheFileChannelInEveryOperation() async throws {
    let world = try await World(bobMode: "file", aliceMode: "file")
    try FileManager.default.removeItem(atPath: world.folder.file("box/MAILBOX.md"))
    let status = try await world.run(["--as", "alice", "--json", "status"])
    #expect(status.status == 4, "status is degraded: \(status.stdout) \(status.stderr)")
    let channels = try #require(try status.json()["channels"] as? [[String: Any]], "channels")
    let file = channels.first { $0["id"] as? String == "file" }
    #expect(file?["health"] as? String == "degraded", "the file channel is not ok")
    #expect(
      (file?["detail"] as? String)?.contains("MAILBOX.md") == true, "and the path is named")

    let inbox = try await world.run(["--as", "alice", "--json", "inbox"])
    let degraded = try #require(try inbox.json()["degraded"] as? [[String: Any]], "degraded")
    #expect(degraded.first?["channel"] as? String == "file", "inbox names the channel")

    let sent = try await world.run(
      [
        "--as", "alice", "--json", "send", "--to", "bob", "--tag", "T", "--subject", "s",
        "--body-file", "-",
      ], stdin: "body\n")
    #expect(sent.status != 0, "the send fails: \(sent.stdout)")
    #expect(world.folder.read("box/MAILBOX.md") == nil, "no mailbox was created by the send")
  }

  @Test func theSendNeverCreatesTheFoldersOfAMissingMailbox() async throws {
    let world = try await World(bobMode: "file", aliceMode: "file")
    try FileManager.default.removeItem(atPath: world.folder.file("box"))
    let sent = try await world.run(
      [
        "--as", "alice", "--json", "send", "--to", "bob", "--tag", "T", "--subject", "s",
        "--body-file", "-",
      ], stdin: "body\n")
    #expect(sent.status != 0, "the send fails: \(sent.stdout)")
    #expect(
      !FileManager.default.fileExists(atPath: world.folder.file("box")),
      "the folder was not created either")
  }

  @Test func sendWhileTheServiceIsDownExitsThreeAndResendFinishesIt() async throws {
    let world = try await World()
    await world.service.stop()
    let sent = try await world.run(
      [
        "--as", "alice", "--channel-timeout", "60", "--json", "send", "--to", "bob", "--tag", "T",
        "--subject", "s", "--body-file", "-",
      ], stdin: "body\n")
    #expect(sent.status == 3, "partial: \(sent.stdout) \(sent.stderr)")
    let mailID = try #require(try sent.json()["mail_id"] as? String, "Mail-Id")
    try await world.service.restart()
    let resent = try await world.run(["--as", "alice", "--json", "resend", mailID])
    #expect(resent.status == 0, "resend delivers the missing copy: \(resent.stdout)")
    let boxText = world.folder.read("box/MAILBOX.md") ?? ""
    #expect(boxText.components(separatedBy: "Mail-Id: \(mailID)").count == 2, "one file entry only")
  }

  @Test func usageErrorsAreExitTwoAndJSONModeGivesAnErrorDocument() async throws {
    let world = try await World()
    let plain = try await world.run(["status"])
    #expect(plain.status == 2 && plain.stdout.isEmpty, "no --as: \(plain.stderr)")
    let json = try await world.run(["--json", "--as", "alice", "bogus"])
    #expect(json.status == 2 && json.stdout.isEmpty, "bogus operation")
    let error = try #require(try json.errorDocument()["error"] as? [String: Any], "error document")
    #expect(error["code"] as? String == "usage", "code usage")
    let unknown = try await world.run(
      [
        "--as", "alice", "--json", "send", "--to", "carol", "--tag", "T", "--subject", "s",
        "--body-file", "-",
      ],
      stdin: "b\n")
    #expect(unknown.status == 2, "unknown recipient is a usage error: \(unknown.stderr)")
  }

  @Test func aBodyLineThatWouldBreakTheFileFormatIsRefusedBeforeAnythingIsSent() async throws {
    let world = try await World()
    let sent = try await world.run(
      ["--as", "alice", "send", "--to", "bob", "--tag", "T", "--subject", "s", "--body-file", "-"],
      stdin: "fine\n## sneaky header\n")
    #expect(sent.status == 2, "usage error: \(sent.stderr)")
    #expect(
      !(world.folder.read("box/MAILBOX.md") ?? "").contains("sneaky"), "nothing written to the file"
    )
    #expect(
      try await world.service.run(["inbox"], as: world.bob).stdout.contains("sneaky") == false,
      "nothing on commline")
  }

  @Test func aBrokenSettingsScriptFallsBackToTheCacheAndSaysSo() async throws {
    let world = try await World()
    await #expect(
      try world.run(["--as", "bob", "status"]).status == 0, "first call fills the cache")
    try "#!/bin/bash\nexit 1\n".write(
      toFile: "\(world.home)/.config/agent-mail/agents_settings_bob.sh", atomically: true,
      encoding: .utf8)
    let inbox = try await world.run(["--as", "bob", "inbox"])
    #expect(inbox.status == 4, "degraded read: \(inbox.stderr)")
    #expect(
      inbox.stderr.contains("degraded") && inbox.stderr.contains("settings"),
      "the line says why: \(inbox.stderr)")
  }

  private static let retiredMaster =
    #"{"version":1,"families":{"fam":{"retired":true}},"agents":{"alice":{"family":"fam"}}}"#

  /// The master is newer than the cache, or older than it and says the family is retired.
  @Test(arguments: [
    (#"{"version":1,"families":{"fam":{}},"agents":{"alice":{"family":"fam"}}}"#, false),
    (Self.retiredMaster, false), (Self.retiredMaster, true),
  ])
  func aSendNeverUsesCachedSettingsThatTheMasterHasOvertaken(
    master: String, writtenBeforeTheCache: Bool
  ) async throws {
    let world = try await World(bobMode: "commline", aliceMode: "commline")
    let settings = "\(world.home)/.config/agent-mail"
    func writeMaster() throws {
      try master.write(
        toFile: "\(settings)/agents_settings.json", atomically: true, encoding: .utf8)
    }
    if writtenBeforeTheCache { try writeMaster() }
    await #expect(try world.run(["--as", "alice", "status"]).status == 0, "the cache is written")
    if !writtenBeforeTheCache { try writeMaster() }
    try "#!/bin/bash\nexit 1\n".write(
      toFile: "\(settings)/agents_settings_alice.sh", atomically: true, encoding: .utf8)
    let before = world.folder.read("box/MAILBOX.md")

    let sent = try await world.run(
      ["--as", "alice", "send", "--to", "bob", "--tag", "T", "--subject", "s", "--body-file", "-"],
      stdin: "body\n")

    #expect(sent.status == 1, "the send fails: \(sent.stdout) \(sent.stderr)")
    #expect(sent.stderr.contains("nothing was sent"), "and says so: \(sent.stderr)")
    #expect(world.folder.read("box/MAILBOX.md") == before, "nothing reaches the mailbox")
  }

  @Test func anAgentWithoutAFileMailboxSendsThroughCachedSettings() async throws {
    let world = try await World(bobMode: "commline", aliceMode: "commline")
    try world.writeSettings(agent: "alice", mode: "commline", peerMode: "commline", file: false)
    await #expect(try world.run(["--as", "alice", "status"]).status == 0, "the cache is written")
    let settings = "\(world.home)/.config/agent-mail"
    try Self.retiredMaster.write(
      toFile: "\(settings)/agents_settings.json", atomically: true, encoding: .utf8)
    try "#!/bin/bash\nexit 1\n".write(
      toFile: "\(settings)/agents_settings_alice.sh", atomically: true, encoding: .utf8)

    let sent = try await world.run(
      ["--as", "alice", "send", "--to", "bob", "--tag", "T", "--subject", "s", "--body-file", "-"],
      stdin: "body\n")

    #expect(!sent.stderr.contains("nothing was sent"), "no mailbox to protect: \(sent.stderr)")
    #expect(sent.stdout.contains("commline"), "commline carries it: \(sent.stdout) \(sent.stderr)")
  }

  @Test func aBrokenSettingsScriptRoutesASendToTheFileMailboxAndSaysSoInJSON() async throws {
    let world = try await World(bobMode: "commline", aliceMode: "commline")
    await #expect(try world.run(["--as", "alice", "status"]).status == 0, "the cache is written")
    let script = "\(world.home)/.config/agent-mail/agents_settings_alice.sh"
    try "#!/bin/bash\nexit 1\n".write(toFile: script, atomically: true, encoding: .utf8)
    let sent = try await world.run(
      [
        "--as", "alice", "--json", "send", "--to", "bob", "--tag", "T", "--subject", "s",
        "--body-file", "-",
      ], stdin: "body\n")
    let document = try sent.json()
    let channels = (document["results"] as? [[String: Any]])?.compactMap {
      $0["channel"] as? String
    }
    #expect(channels == ["file"], "only the file mailbox was written: \(sent.stdout)")
    #expect(document["route"] as? String == "file", "the route says what was used")
    let degraded = document["degraded"] as? [[String: Any]]
    #expect(degraded?.isEmpty == false, "the JSON names the settings fallback: \(sent.stdout)")
    #expect(
      (world.folder.read("box/MAILBOX.md") ?? "").contains("Mail-Id:"), "the entry is in the file")
  }

  @Test func anEventLogThatCannotBeWrittenIsReportedEvenWhenTheRunFails() async throws {
    let world = try await World()
    let out = try await world.run(["--as", "nobody", "--state-dir", "/dev/null/state", "inbox"])
    #expect(out.status == 1, "no settings: \(out.stderr)")
    #expect(out.stderr.contains("events.jsonl"), "the lost audit line is named: \(out.stderr)")
  }

  @Test func aWaiterLockThatCannotBeTestedIsADegradedStatusNotAQuietNoWaiter() async throws {
    let world = try await World()
    let state = world.folder.file("state/alice")
    try FileManager.default.createDirectory(atPath: state, withIntermediateDirectories: true)
    let lock = "\(state)/waiter.lock"
    FileManager.default.createFile(atPath: lock, contents: nil, attributes: [.posixPermissions: 0])
    let out = try await world.run(["--as", "alice", "status"])
    #expect(out.status == 4, "degraded: \(out.stdout) \(out.stderr)")
    #expect(out.stderr.contains("waiter"), "the probe failure is named: \(out.stderr)")
  }

  @Test func noSettingsAtAllFailsLoudlyNamingTheScript() async throws {
    let world = try await World()
    let missing = try await world.run(["--as", "nobody", "inbox"])
    #expect(missing.status == 1, "exit 1")
    #expect(
      missing.stderr.contains("agents_settings_nobody.sh"),
      "names the expected script: \(missing.stderr)")
  }

  @Test func defaultFoldersComeFromHomeAtRunTimeAndFlagsOverrideThem() async throws {
    let world = try await World()
    await #expect(
      try world.run(["--as", "alice", "status"]).status == 0, "default settings folder under HOME")
    #expect(
      FileManager.default.fileExists(
        atPath: "\(world.home)/.local/state/agent-mail/alice/channels.cache.json"),
      "the bootstrap state folder defaults to HOME/.local/state/agent-mail/<name>")
    let moved = world.folder.file("elsewhere")
    try FileManager.default.createDirectory(atPath: moved, withIntermediateDirectories: true)
    let other = try await world.run([
      "--as", "alice", "--settings-dir", moved, "--state-dir", moved, "inbox",
    ])
    #expect(other.status == 1, "an empty settings folder has no script: \(other.stderr)")
    let viaEnvironment = try await world.run(
      ["--as", "alice", "--state-dir", moved, "inbox"],
      extraEnvironment: ["AGENT_MAIL_SETTINGS_DIR": moved])
    #expect(viaEnvironment.status == 1, "the environment variable moves the folder too")
    let status = try await world.run(
      ["--as", "alice", "--settings-dir", moved, "--state-dir", moved, "status"])
    #expect(status.status == 4, "status still answers without settings, degraded: \(status.stderr)")
    #expect(status.stdout.contains("settings none"), "and says there are none: \(status.stdout)")
  }

  @Test func agentsThatShareAStateFolderKeepTheirOwnSettingsCache() async throws {
    let world = try await World()
    let shared = world.folder.file("shared")
    try FileManager.default.createDirectory(
      atPath: shared, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    for agent in ["alice", "bob"] {
      _ = try await world.run(["--as", agent, "--state-dir", shared, "status"])
    }
    try "#!/bin/bash\nexit 1\n".write(
      toFile: "\(world.home)/.config/agent-mail/agents_settings_alice.sh", atomically: false,
      encoding: .utf8)

    let status = try await world.run(["--as", "alice", "--state-dir", shared, "--json", "status"])

    #expect(status.stdout.contains("cache"), "alice still has a cache of her own: \(status.stdout)")
    #expect(status.stdout.contains("\"agent\":\"alice\""), "and it is hers: \(status.stdout)")
  }

  @Test(arguments: ["others can write it", "it is a link"])
  func anUntrustedStateFolderStopsTheFacade(fault: String) async throws {
    let world = try await World()
    let state = world.folder.file("state/alice")
    let elsewhere = world.folder.file("state/real")
    try FileManager.default.createDirectory(
      atPath: fault == "it is a link" ? elsewhere : state, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    if fault == "it is a link" {
      try FileManager.default.createSymbolicLink(atPath: state, withDestinationPath: elsewhere)
    } else {
      #expect(chmod(state, 0o777) == 0, "the folder is opened to everyone")
    }

    let result = try await world.run(["--as", "alice", "--json", "inbox"])

    #expect(result.status == 1, "exit 1: \(result.stdout)")
    #expect(result.stderr.contains("state_dir_untrusted"), "the code: \(result.stderr)")
  }

  @Test func nothingIsWrittenIntoAChosenStateFolderThatOthersCanWrite() async throws {
    let world = try await World()
    let state = world.folder.file("state/alice")
    try FileManager.default.createDirectory(atPath: state, withIntermediateDirectories: true)
    #expect(chmod(state, 0o777) == 0, "the folder is opened to everyone")

    let result = try await world.run(["--as", "alice", "--state-dir", state, "--json", "inbox"])

    #expect(result.stderr.contains("state_dir_untrusted"), "refused: \(result.stderr)")
    let left = try FileManager.default.contentsOfDirectory(atPath: state)
    #expect(left.isEmpty, "and no cache or event log is written there: \(left)")
  }

  @Test func theRealHomeIsNeverTouched() async throws {
    let before = [".config/agent-mail", ".local/state/agent-mail"].map {
      FileManager.default.fileExists(atPath: "\(realHome)/\($0)")
    }
    let world = try await World()
    _ = try await world.run(["--as", "alice", "status"])
    _ = try await world.run(["--as", "bob", "inbox"])
    let after = [".config/agent-mail", ".local/state/agent-mail"].map {
      FileManager.default.fileExists(atPath: "\(realHome)/\($0)")
    }
    #expect(before == after, "the real home's agent-mail folders are unchanged: \(before) \(after)")
  }

  @Test func waitReturnsAtOnceWhenMailIsPending() async throws {
    let world = try await World()
    _ = try await world.run(
      [
        "--as", "alice", "send", "--to", "bob", "--tag", "T", "--subject", "pending", "--body-file",
        "-",
      ],
      stdin: "x\n")
    let waited = try await world.run(["--as", "bob", "wait"])
    #expect(waited.status == 0, "mail: \(waited.stderr)")
    #expect(waited.stdout.hasPrefix("MAIL for bob: "), "text: \(waited.stdout)")
    #expect(waited.stdout.contains("from alice: pending"), "sender and subject: \(waited.stdout)")
  }

  @Test func aSecondInterruptEndsASendBlockedOnStandardInput() async throws {
    let world = try await World()
    let send = try world.start(
      [
        "--as", "alice", "send", "--to", "bob", "--tag", "INFO", "--subject", "S", "--body-file",
        "-",
      ],
      keepStdinOpen: true)
    try await Task.sleep(for: .seconds(1))
    kill(send.process.processIdentifier, SIGINT)
    // Signals that arrive before the first one is handled count as one, so it is sent again until
    // the process has ended.
    _ = await eventually {
      if send.isRunning { kill(send.process.processIdentifier, SIGINT) }
      return !send.isRunning
    }
    await #expect(
      send.outcomeOnExit() != nil,
      "the second Ctrl-C ends the process although the read on standard input never returns")
    if send.isRunning { kill(send.process.processIdentifier, SIGKILL) }
  }

  @Test func theWaiterLockSignalsAndNoLeakedChild() async throws {
    let world = try await World()
    let first = try world.start(["--as", "bob", "wait", "--poll-seconds", "0.3"])
    let listening = try await eventually {
      try await world.run(["--as", "bob", "wait", "--running"]).status == 0
    }
    #expect(listening, "a waiter runs")
    let parked = await eventually { await world.commlineWaitProcesses() == 1 }
    #expect(parked, "and it has its commline wait")
    let second = try await world.run(["--as", "bob", "wait"])
    #expect(second.status == 6, "exit 6 for a second waiter: \(second.stderr)")
    await #expect(world.commlineWaitProcesses() == 1, "one parked commline wait")
    first.terminate()
    let ended = await first.outcomeOnExit()
    #expect(ended != nil, "SIGTERM stops the waiter")
    await #expect(
      try world.run(["--as", "bob", "wait", "--running"]).status == 1, "no waiter after the stop")
    // The waiter has exited, and it exits only after its child has.
    await #expect(world.commlineWaitProcesses() == 0, "no commline wait left behind")
  }

  @Test func aMailSentWhileTheWaiterIsParkedWakesIt() async throws {
    let world = try await World()
    let waiter = try world.start(["--as", "bob", "--json", "wait", "--poll-seconds", "0.3"])
    let parked = await eventually { await world.commlineWaitProcesses() == 1 }
    #expect(parked, "the waiter is parked before the mail is sent")
    _ = try await world.run(
      [
        "--as", "alice", "send", "--to", "bob", "--tag", "T", "--subject", "wake", "--body-file",
        "-",
      ],
      stdin: "x\n")
    let outcomeOutcome = await waiter.outcomeOnExit()
    let outcome = try #require(outcomeOutcome, "the waiter ended")
    #expect(outcome.status == 0, "mail woke it: \(outcome.stderr)")
    #expect(try outcome.json()["outcome"] as? String == "mail", "json outcome")
  }
}
