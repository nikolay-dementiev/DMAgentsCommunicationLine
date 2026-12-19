import CommunicationLineDomain
import CommunicationLineInstall
import Foundation
import Testing

@Suite(.timeLimit(.minutes(10))) struct InstallEndToEndTests {
  @Test func test_installAddWaitReadAcknowledgeUpgradeUninstallInstall() async throws {
    let world = try InstalledWorld()

    // 1. Install: programs, store, owner token.
    let first = try await world.install()
    #expect(!first.upgraded, "a first install")
    #expect(first.ownerTokenIssued, "the owner credential is issued once")
    let bundled = FileManager.default.enumerator(atPath: world.layout.binFolder.path)?
      .compactMap { $0 as? String }.contains { $0.hasSuffix("settings-defaults.json") }
    #expect(bundled == true, "the installed service has its defaults next to it")
    let ownerToken = try String(contentsOf: world.layout.ownerTokenURL, encoding: .utf8)

    // 2. Two agents of one family.
    let alice = try await world.addAgent(family: "ops", name: "alice")
    let bob = try await world.addAgent(family: "ops", name: "bob")

    // 3. Bob's waiter parks; Alice sends; it wakes.
    let waiter = try world.spawn(["wait", "--until-mail"], tokenFile: bob.tokenFile)
    while !isListening(
      principalFields(
        in: try await world.run(["principal", "list"], tokenFile: world.layout.ownerTokenURL.path)
          .out)[bob.principalID])
    {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(waiter.isRunning, "the waiter is parked")
    let sent = try await world.run(
      ["send", "--to", bob.principalID, "--subject", "hello", "--body", "text"],
      tokenFile: alice.tokenFile)
    #expect(sent.status == 0, "send: \(sent.err)")
    #expect(await waiter.waitForExit() == 0, "the waiter woke")
    #expect(waiter.standardOutput == "mail\n", "and said why")

    // 4. Read and acknowledge.
    let inbox = try await world.inboxIDs(tokenFile: bob.tokenFile)
    #expect(inbox == [sent.out], "bob has the one message")
    let read = try await world.run(["read", sent.out], tokenFile: bob.tokenFile)
    #expect(read.out.contains("Subject: hello"), "the subject")
    #expect(
      try await world.run(["acknowledge", sent.out], tokenFile: bob.tokenFile).status == 0, "ack")
    #expect(try await world.inboxIDs(tokenFile: bob.tokenFile).isEmpty, "the inbox is empty again")

    // 5. A message stays pending across an upgrade.
    let pending = try await world.run(
      ["send", "--to", bob.principalID, "--subject", "later", "--body", "text"],
      tokenFile: alice.tokenFile)
    let upgrade = try await world.install()
    #expect(upgrade.upgraded, "the second install is an upgrade")
    #expect(!upgrade.ownerTokenIssued, "no second owner credential")
    #expect(
      try await world.inboxIDs(tokenFile: bob.tokenFile) == [pending.out], "pending mail survived")
    await #expect(
      throws: UninstallError.pendingMail(count: 1, storeFolder: world.layout.storeFolder.path)
    ) {
      _ = try await world.uninstall(deleteData: true)
    }
    #expect(
      FileManager.default.fileExists(atPath: world.layout.databaseURL.path),
      "deleting the data was refused and the database is there")

    // 6. Uninstall leaves the store, and nothing else.
    let removed = try await world.uninstall(deleteData: false)
    #expect(!removed.storeDeleted, "the data was kept")
    #expect(world.filesOutsideTheStore().isEmpty, "\(world.filesOutsideTheStore())")
    #expect(
      !FileManager.default.fileExists(atPath: world.layout.binFolder.path), "no programs left")

    // 7. Install on the kept store: the old owner token still works.
    let again = try await world.install()
    #expect(!again.ownerTokenIssued, "the kept owner credential is reused")
    #expect(
      try String(contentsOf: world.layout.ownerTokenURL, encoding: .utf8) == ownerToken,
      "the token file is the same")
    let rules = try await world.run(["rule", "list"], tokenFile: world.layout.ownerTokenURL.path)
    #expect(rules.status == 0, "the old owner token works: \(rules.err)")
    #expect(
      try await world.inboxIDs(tokenFile: bob.tokenFile) == [pending.out],
      "and the mail is still there")
  }

  @Test func test_aCleanInstallAndUninstallWithData_leavesNoFileInTheHome() async throws {
    let world = try InstalledWorld()
    _ = try await world.install()
    _ = try await world.addAgent(family: "ops", name: "alice")

    let removed = try await world.uninstall(deleteData: true)

    #expect(removed.storeDeleted, "the store went with it")
    #expect(world.filesOutsideTheStore().isEmpty, "\(world.filesOutsideTheStore())")
    #expect(
      !FileManager.default.fileExists(atPath: world.layout.supportFolder.path),
      "no install folder is left")
    #expect(world.launchd.calls.last == "bootout", "the service was stopped")
  }

  @Test func test_aLostOwnerToken_isRecoveredWithoutLosingMail_andTheOldTokenStopsWorking()
    async throws
  {
    let world = try InstalledWorld()
    _ = try await world.install()
    let alice = try await world.addAgent(family: "ops", name: "alice")
    let bob = try await world.addAgent(family: "ops", name: "bob")
    let sent = try await world.run(
      ["send", "--to", bob.principalID, "--subject", "keep", "--body", "text"],
      tokenFile: alice.tokenFile)
    let oldToken = try String(contentsOf: world.layout.ownerTokenURL, encoding: .utf8)
    try FileManager.default.removeItem(at: world.layout.ownerTokenURL)

    let report = try await world.recoverOwner()

    #expect(report.ownerTokenPath == world.layout.ownerTokenURL.path, "the new file is reported")
    let fresh = try await world.run(["rule", "list"], tokenFile: world.layout.ownerTokenURL.path)
    #expect(fresh.status == 0, "the new owner token works: \(fresh.err)")
    let oldFile = world.home.url.appendingPathComponent("old.token").path
    FileManager.default.createFile(
      atPath: oldFile, contents: Data(oldToken.utf8), attributes: [.posixPermissions: 0o600])
    #expect(
      try await world.run(["rule", "list"], tokenFile: oldFile).status != 0,
      "the old owner token no longer works")
    #expect(
      try await world.inboxIDs(tokenFile: bob.tokenFile) == [sent.out], "pending mail survived")
  }

  @Test func test_aRegistrationThatNeverStartsTheService_failsTheInstallAndDoesNotHang()
    async throws
  {
    let world = try InstalledWorld(startsService: false, readinessSeconds: 1)
    var failure: InstallError?
    do {
      _ = try await world.install()
    } catch let error as InstallError {
      failure = error
    }

    guard case .serviceNotReady? = failure else {
      Issue.record("expected the service-not-ready error, got \(String(describing: failure))")
      return
    }
    let waits = world.readinessWait.requests
    #expect(waits.count == 1, "the installer waited for the service once: \(waits)")
    #expect(
      (waits.first ?? .infinity) <= 1,
      "the wait for a service that never answers is limited to the 1 s that was set: \(waits)")
    #expect(
      !FileManager.default.fileExists(atPath: world.layout.ownerTokenURL.path),
      "no owner token for a service that never started")
  }
}

@Suite(.timeLimit(.minutes(10))) struct MailProgramsEndToEndTests {
  /// Two agents who share one mailbox file, so that no service is needed for their mail.
  private func writeSettings(under home: URL) throws {
    let manager = FileManager.default
    let box = home.appendingPathComponent("box", isDirectory: true)
    let settings = home.appendingPathComponent(".config/agent-mail", isDirectory: true)
    for folder in [box, settings] {
      try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try Data().write(to: box.appendingPathComponent("MAILBOX.md"))
    for (agent, role, peer, peerRole) in [
      ("alice", "ALPHA", "bob", "BETA"), ("bob", "BETA", "alice", "ALPHA"),
    ] {
      let document: [String: Any] = [
        "version": 1, "agent": agent, "family": "fam", "mode": "file",
        "state_dir": home.appendingPathComponent("state/\(agent)").path,
        "file": [
          "format": "markdown-headers", "arrow": "->",
          "mailbox": box.appendingPathComponent("MAILBOX.md").path, "role": role,
          "seen": box.appendingPathComponent("\(role).seen").path,
          "lock": box.appendingPathComponent("append.lock").path,
        ],
        "peers": [["name": peer, "role": peerRole, "mode": "file"]],
      ]
      let data = settings.appendingPathComponent("\(agent).json")
      try JSONSerialization.data(withJSONObject: document).write(to: data)
      let script = settings.appendingPathComponent("agents_settings_\(agent).sh")
      try Data("#!/bin/bash\ncat '\(data.path)'\n".utf8).write(to: script)
      try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }
  }

  private func fileNumber(_ url: URL) throws -> UInt64 {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return try #require((attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
  }

  @Test func test_aWaiterOfTheInstalledAgentMail_stillWakes_afterAnUpgrade() async throws {
    let world = try InstalledWorld()
    _ = try await world.install()
    let mail = MailLayout(home: world.home.url)
    try writeSettings(under: world.home.url)
    let environment = ["HOME": world.home.url.path, "PATH": "/usr/bin:/bin", "LC_ALL": "C"]
    let agentMail = mail.program("agent-mail")

    let waiter = try Child(
      agentMail, ["--as", "bob", "wait", "--poll-seconds", "0.3"], environment: environment)
    defer { if waiter.isRunning { waiter.terminate() } }
    while try await Child(
      agentMail, ["--as", "bob", "wait", "--running"], environment: environment
    ).waitForExit() != 0 {
      try #require(waiter.isRunning, "the waiter ended: \(waiter.standardError)")
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(waiter.isRunning, "the waiter is parked: \(waiter.standardError)")
    let before = try fileNumber(agentMail)

    let upgrade = try await world.install()

    #expect(upgrade.mail?.upgraded == true, "the mail programs were upgraded")
    #expect(try fileNumber(agentMail) != before, "the program is a new file, not a rewritten one")
    #expect(waiter.isRunning, "the upgrade did not end the waiter")
    let send = try Child(
      agentMail,
      ["--as", "alice", "send", "--to", "bob", "--tag", "T", "--subject", "s", "--body-file", "-"],
      input: "x\n", environment: environment)
    #expect(await send.waitForExit() == 0, "sent: \(send.standardError)")
    #expect(await waiter.waitForExit() == 0, "it woke: \(waiter.standardError)")
    #expect(
      waiter.standardOutput.contains("from alice: s"), "for that mail: \(waiter.standardOutput)")
    _ = try await world.uninstall(deleteData: true)
  }

  @Test func test_everyInstalledMailProgram_printsTheRelease() async throws {
    let world = try InstalledWorld()
    _ = try await world.install()

    for name in MailLayout.programNames {
      let child = try Child(MailLayout(home: world.home.url).program(name), ["--version"])
      #expect(await child.waitForExit() == 0, "\(name): \(child.standardError)")
      #expect(child.standardOutput == "\(ProductVersion.current)\n", "\(name)")
    }
    _ = try await world.uninstall(deleteData: true)
  }
}
