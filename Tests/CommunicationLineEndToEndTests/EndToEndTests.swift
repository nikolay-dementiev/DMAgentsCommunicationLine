import Foundation
import Testing

@Suite(.timeLimit(.minutes(10))) struct EndToEndTests {
  @Test func test_twoFamilies_sendInboxReadAcknowledge_throughSeparateProcesses() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    let carol = try await world.enrol(family: "B", name: "carol")

    let refused = try await world.run(
      ["send", "--to", carol.id, "--subject", "s", "--body", "b"], token: alice.token)
    #expect(refused.status == 5, "no rule yet: permission, not success (\(refused.err))")
    try world.require(await world.asOwner(["rule", "add", "A", "B"]), "rule add")
    let toCarol = try await world.send(from: alice, to: carol, subject: "across")
    let back = try await world.run(
      ["send", "--to", alice.id, "--subject", "s", "--body", "b"], token: carol.token)
    #expect(back.status == 5, "the rule opens one direction only")

    let hello = try await world.send(from: alice, to: bob, subject: "hello")
    #expect(try await world.inboxIDs(of: bob) == [hello], "bob has the one message")
    #expect(try await world.inboxIDs(of: carol) == [toCarol], "carol has hers")
    let read = try await world.run(["read", hello], token: bob.token)
    #expect(read.out.contains("Subject: hello"), "subject")
    #expect(read.out.hasSuffix("body of hello"), "body")
    let stranger = try await world.run(["read", hello], token: carol.token)
    #expect(stranger.status == 6, "another pair's message is not found (\(stranger.err))")

    #expect(
      try await world.run(["acknowledge", hello], token: bob.token).status == 0, "acknowledge")
    #expect(try await world.inboxIDs(of: bob) == [], "an acknowledged message leaves the inbox")
  }

  @Test func test_wait_wakesWhenAnotherProcessSends_andTimesOutOtherwise() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")

    let quiet = try await world.run(["wait", "--timeout", "1"], token: bob.token)
    #expect(quiet.status == 9, "no mail: timed out, status 9 (\(quiet.err))")

    let waiter = try world.spawn(["wait", "--timeout", "900"], token: bob.token)
    try await world.waitUntilListening(bob)
    #expect(waiter.isRunning, "the waiter is parked")
    _ = try await world.send(from: alice, to: bob, subject: "wake up")

    #expect(await waiter.waitForExit() == 0, "it woke on the mail, not at its timeout")
    #expect(waiter.standardOutput == "mail\n", "and said why")
  }

  @Test func test_manyProcessesSendAtOnce_andFourWaitAtOnce() async throws {
    let world = try await EndToEndWorld.make()
    let target = try await world.enrol(family: "A", name: "target")
    let senders = try await sequentially(1...8) {
      try await world.enrol(family: "A", name: "sender\($0)")
    }
    let waiters = try await sequentially(1...4) {
      try await world.enrol(family: "A", name: "waiter\($0)")
    }
    let poster = try await world.enrol(family: "A", name: "poster")

    let parked = try waiters.map {
      try world.spawn(["wait", "--timeout", "900"], token: $0.token)
    }
    defer { parked.filter(\.isRunning).forEach { $0.terminate() } }
    try await world.waitUntilListening(waiters[0], waiters[1], waiters[2], waiters[3])
    _ = try await world.send(from: poster, to: waiters[0], subject: "for waiter 1")
    _ = try await world.send(from: poster, to: waiters[2], subject: "for waiter 3")

    #expect(await parked[0].waitForExit() == 0, "waiter 1 woke for its own mail")
    #expect(await parked[2].waitForExit() == 0, "waiter 3 woke for its own mail")
    #expect(parked[1].isRunning && parked[3].isRunning, "the others are still parked")

    let sends = try senders.enumerated().map { index, sender in
      try world.spawn(
        ["send", "--to", target.id, "--subject", "burst-\(index)", "--body", "b"],
        token: sender.token)
    }
    for (index, send) in sends.enumerated() {
      #expect(
        await send.waitForExit() == 0, "send \(index) succeeded: \(send.standardError)")
    }
    #expect(parked[1].isRunning, "waiter 2 is still parked: nothing was for it")
    #expect(parked[3].isRunning, "waiter 4 is still parked: nothing was for it")
    #expect(
      try await world.inboxIDs(of: waiters[1]).isEmpty, "nothing reached waiter 2's inbox")
    #expect(
      try await world.inboxIDs(of: waiters[3]).isEmpty, "nothing reached waiter 4's inbox")

    let ids = try await world.inboxIDs(of: target)
    #expect(ids.count == 8, "all eight messages arrived, none lost")
    #expect(Set(ids).count == 8, "and none twice")
    let page = try await world.run(["inbox"], token: target.token).out
    for index in 0..<8 {
      #expect(page.contains("burst-\(index)"), "the message of sender \(index) is there")
    }
  }

  @Test func test_afterARestart_pendingMailAndTokensSurvive() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    let sent = try await sequentially(1...3) {
      try await world.send(from: alice, to: bob, subject: "keep-\($0)")
    }

    #expect(await world.stopService() == 0, "SIGTERM is a clean stop")
    #expect(!FileManager.default.fileExists(atPath: world.socketPath), "the socket is gone")
    let down = try await world.run(["inbox"], token: bob.token)
    #expect(down.status == 3, "with no service the command says so (\(down.err))")
    try await world.startService()

    #expect(
      try await world.inboxIDs(of: bob) == sent, "the same mail, in order, with the same token")
  }

  @Test func test_aSecondServiceOnTheSameStore_exitsAtOnce_andTheFirstKeepsServing() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")

    let second = try world.startSecondInstance()

    #expect(
      await second.waitForExit() == 3, "it refused to start: \(second.standardError)")
    #expect(second.standardError.contains("already running"), "and said why")
    #expect(try await world.inboxIDs(of: alice) == [], "the first instance still answers")
  }

  @Test func test_aTokenNeverAppearsInTheCommandLineOrTheEnvironmentOfAProcess() async throws {
    let world = try await EndToEndWorld.make()
    let bob = try await world.enrol(family: "A", name: "bob")
    let parked = try world.spawn(["wait", "--timeout", "900"], token: bob.token)
    defer { parked.terminate() }
    try await world.waitUntilListening(bob)

    let listing = try Child(
      URL(fileURLWithPath: "/bin/ps"), ["-wwE", "-o", "command=", "-p", String(parked.identifier)])
    #expect(await listing.waitForExit() == 0, "ps ran")

    #expect(parked.isRunning, "the process was alive when it was inspected")
    #expect(!listing.standardOutput.isEmpty, "ps listed the process")
    #expect(
      !listing.standardOutput.contains(bob.token),
      "the token is in neither the arguments nor the environment")
    parked.terminate()
  }

  @Test func test_unsafeTokenInput_isRefusedByTheRealProcess() async throws {
    let world = try await EndToEndWorld.make()
    let bob = try await world.enrol(family: "A", name: "bob")
    let loose = world.tokenFile(holding: bob.token)
    chmod(loose, 0o644)

    let open = try await world.run(["--token-file", loose, "inbox"])
    let argument = try await world.run(["--token", bob.token, "inbox"])
    let piped = try Child(
      try builtExecutable("commline"), ["--store", world.store.path, "inbox"],
      input: bob.token + "\n")

    #expect(open.status == 10, "a 0644 token file is refused: \(open.err)")
    #expect(argument.status == 2, "a token argument is refused: \(argument.err)")
    #expect(!argument.err.contains(bob.token), "and never echoed")
    #expect(await piped.waitForExit() == 0, "a token on standard input works")
  }
}

/// A terminal that was closed leaves a standard error nothing can be written to. The exit status
/// still has to say what happened.
struct ClosedStandardErrorEndToEndTests {
  @Test func test_aFailureWithAClosedStandardError_keepsItsExitStatus() async throws {
    let commline = try builtExecutable("commline").path

    let status = try await offPool { () throws -> Int32? in
      let child = try Child(
        URL(fileURLWithPath: "/bin/sh"), ["-c", "exec \"$0\" no-such-command 2>&-", commline])
      return child.waitForExit()
    }

    #expect(status == 2, "a usage error, not a crash")
  }

  /// `2>&1 | tee log`, where Ctrl-C has ended the reader first.
  @Test func test_aFailureWithABrokenPipeAsStandardError_keepsItsExitStatus() async throws {
    let commline = try builtExecutable("commline")

    let pipe = Pipe()
    try pipe.fileHandleForReading.close()
    let process = Process()
    process.executableURL = commline
    process.arguments = ["no-such-command"]
    process.standardError = pipe

    let status = try await withCheckedThrowingContinuation { continuation in
      process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
      do { try process.run() } catch { continuation.resume(throwing: error) }
    }

    #expect(status == 2, "a usage error, not the signal of the pipe")
  }
}
