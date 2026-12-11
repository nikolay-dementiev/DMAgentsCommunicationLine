import AgentMailDomain
import AgentMailKit
import Foundation
import Testing

@Suite struct FlipToolTests {
  private func json(_ result: KitResult) throws -> [String: Any] {
    try #require(
      try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
      "stdout is a JSON object: \(result.stdout) \(result.stderr)")
  }

  // MARK: - Usage and terminal

  @Test func badCommandLinesAreUsageErrors() async throws {
    let world = try ToolWorld()
    let terminal = ScriptedTerminal()
    for arguments in [[], ["bob"], ["bob", "turbo"], ["ghost", "file"], ["bob", "file", "x"]] {
      let result = await world.run(.flip, arguments, terminal: terminal)
      #expect(result.status == 2, "\(arguments) is a usage error")
    }
    let unknown = await world.run(.flip, ["--bogus", "bob", "file"], terminal: terminal)
    #expect(unknown.status == 2, "an unknown option is a usage error")
  }

  @Test func withoutATerminalNothingChangesAndTheRefusalIsLogged() async throws {
    let world = try ToolWorld()
    let before = world.masterBytes
    let result = await world.run(
      .flip, ["bob", "file", "--json"], terminal: ScriptedTerminal(interactive: false))
    #expect(result.status == 3, "refused, nothing changed")
    #expect(world.masterBytes == before, "the master is untouched")
    let refusal = try json(result)["refusal"] as? [String: Any]
    #expect(refusal?["code"] as? String == "no_terminal", "named by its code")
    #expect(world.logLines().last?["result"] as? String == "refused", "the refusal is logged")
    #expect(world.logLines().last?["code"] as? String == "no_terminal", "with its code")
  }

  // MARK: - To file

  @Test func aFlipToFileNeedsNoCommlineAndNoPrompt() async throws {
    let world = try ToolWorld()
    world.directory.failure = KitFailure(code: "commline_unreachable", message: "stopped")
    let terminal = ScriptedTerminal()
    let result = await world.run(.flip, ["bob", "file", "--json"], terminal: terminal)
    #expect(result.status == 0, "done: \(result.stderr)")
    #expect(try world.mode(of: "bob") == .file, "the master holds file")
    #expect(world.directory.calls == 0, "commline was not asked")
    #expect(terminal.asked.isEmpty, "the safe direction asks nothing")
    let document = try json(result)
    #expect(document["result"] as? String == "flipped", "result")
    #expect(document["from"] as? String == "dual", "from")
    #expect((document["readback"] as? [String: Any])?["mode"] as? String == "file", "read back")
    #expect(world.logLines().last?["result"] as? String == "ok", "logged")
  }

  @Test func theReadBackGoesThroughTheAgentsOwnScript() async throws {
    let world = try ToolWorld(generate: false)
    let before = world.masterBytes
    let result = await world.run(.flip, ["bob", "file"], terminal: ScriptedTerminal())
    #expect(result.status == 1, "without the agent's script the read-back fails: \(result.stdout)")
    #expect(world.masterBytes == before, "so the previous master is restored")
    #expect(world.logLines().last?["result"] as? String == "failed", "and the failure is logged")
  }

  @Test func theSameModeIsANoOp() async throws {
    let world = try ToolWorld()
    let before = world.masterBytes
    let result = await world.run(.flip, ["bob", "dual", "--json"], terminal: ScriptedTerminal())
    #expect(result.status == 0, "done")
    #expect(try json(result)["result"] as? String == "unchanged", "reported as unchanged")
    #expect(world.masterBytes == before, "nothing written")
  }

  // MARK: - To dual or commline

  @Test func aFlipToDualAsksAndWritesOnYes() async throws {
    let world = try ToolWorld()
    let terminal = ScriptedTerminal(answers: ["y"])
    let result = await world.run(.flip, ["bob", "commline", "--json"], terminal: terminal)
    #expect(result.status == 0, "done: \(result.stderr)")
    #expect(try world.mode(of: "bob") == .commline, "the master holds commline")
    #expect(terminal.asked.count == 1, "one question")
    #expect(terminal.asked[0].contains("bob"), "the question names the agent")
    let document = try json(result)
    #expect((document["unhandled"] as? [String: Any])?["commline"] as? Int == 2, "pending shown")
    #expect((document["readback"] as? [String: Any])?["mode"] as? String == "commline", "read back")
  }

  @Test(arguments: ["n", "", "no", "maybe"])
  func anythingButYesLeavesTheMasterAlone(answer: String) async throws {
    let world = try ToolWorld()
    let before = world.masterBytes
    let result = await world.run(
      .flip, ["bob", "commline"], terminal: ScriptedTerminal(answers: [answer]))
    #expect(result.status == 3, "declined is a refusal")
    #expect(world.masterBytes == before, "nothing changed")
    #expect(world.logLines().last?["code"] as? String == "declined", "logged as declined")
  }

  @Test func endOfInputIsNotAYes() async throws {
    let world = try ToolWorld()
    let before = world.masterBytes
    let result = await world.run(
      .flip, ["bob", "commline"], terminal: ScriptedTerminal(answers: [nil]))
    #expect(result.status == 3, "declined")
    #expect(world.masterBytes == before, "nothing changed")
  }

  @Test func unhandledFileMailIsShownAsAdvisoryInformation() async throws {
    let world = try ToolWorld()
    world.folder.write(
      "box/MAILBOX.md",
      """
      ## 2026-12-02 09:25 [ALPHA -> BETA: INFO] Hello
      Mail-Id: aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa route=file

      Body
      """ + "\n")
    let terminal = ScriptedTerminal(answers: ["y"])
    let result = await world.run(.flip, ["bob", "commline", "--json"], terminal: terminal)
    #expect(result.status == 0, "unhandled mail never blocks a flip: \(result.stderr)")
    #expect(
      (try json(result)["unhandled"] as? [String: Any])?["file"] as? Int == 1,
      "one unhandled file entry is reported")
    #expect(terminal.asked.first?.contains("file 1") == true, "and shown in the question")
  }

  @Test func anUnreadableMailboxIsShownAsUnknownWithItsCauseInTheQuestion() async throws {
    let world = try ToolWorld()
    let mailbox = world.folder.file("box/MAILBOX.md")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: mailbox)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mailbox)
    }
    let terminal = ScriptedTerminal(answers: ["n"])

    _ = await world.run(.flip, ["bob", "commline", "--json"], terminal: terminal)

    let question = terminal.asked.first ?? ""
    #expect(question.contains("file unknown"), "the count is unknown: \(question)")
    #expect(question.contains("MAILBOX.md"), "the cause names the unreadable path: \(question)")
  }

  @Test func aFailedCheckRefusesWithItsCodeBeforeAnyQuestion() async throws {
    let world = try ToolWorld()  // alice has no facade marker
    let terminal = ScriptedTerminal(answers: ["y"])
    let before = world.masterBytes
    let result = await world.run(.flip, ["alice", "dual", "--json"], terminal: terminal)
    #expect(result.status == 3, "refused")
    #expect(
      (try json(result)["refusal"] as? [String: Any])?["code"] as? String
        == "facade_marker_missing", "named by its code")
    #expect(terminal.asked.isEmpty, "no question is asked about a flip that is refused")
    #expect(world.masterBytes == before, "nothing changed")
  }

  @Test func aCommlineThatCannotAnswerIsAFailureAndChangesNothing() async throws {
    let world = try ToolWorld()
    world.directory.failure = KitFailure(code: "commline_unreachable", message: "stopped")
    let before = world.masterBytes
    let result = await world.run(
      .flip, ["bob", "commline"], terminal: ScriptedTerminal(answers: ["y"]))
    #expect(result.status == 1, "failed, not refused")
    #expect(result.stderr.contains("commline_unreachable"), "the cause is named")
    #expect(world.masterBytes == before, "nothing changed")
  }

  @Test func aRetiredFamilyCannotGoBackToFile() async throws {
    let world = try ToolWorld(mutate: {
      var families = $0["families"] as? [String: Any] ?? [:]
      families["fam"] = ["retired": true, "observer_token_file": "/o"]
      $0["families"] = families
      for name in ["alice", "bob"] {
        MasterFixture.edit(&$0, agent: name) {
          $0["file"] = nil
          $0["mode"] = "commline"
        }
      }
    })
    let result = await world.run(
      .flip, ["bob", "file", "--json"], terminal: ScriptedTerminal())
    #expect(result.status == 3, "refused")
    #expect(
      (try json(result)["refusal"] as? [String: Any])?["code"] as? String == "family_retired",
      "named by its code")
  }

  @Test func aFlipToAChannelTheAgentLacksIsRefusedBeforeAnyQuestion() async throws {
    let world = try ToolWorld(mutate: { master in
      var agents = master["agents"] as? [String: Any] ?? [:]
      var bob = agents["bob"] as? [String: Any] ?? [:]
      bob["mode"] = "commline"
      bob["file"] = NSNull()
      agents["bob"] = bob
      master["agents"] = agents
    })
    let terminal = ScriptedTerminal()
    let before = world.masterBytes
    let result = await world.run(.flip, ["bob", "file", "--json"], terminal: terminal)
    #expect(result.status == 3, "a refusal, not a failure: \(result.stdout) \(result.stderr)")
    #expect(terminal.asked.isEmpty, "nothing was asked")
    #expect(world.masterBytes == before, "nothing changed")
    let refusal = try json(result)["refusal"] as? [String: Any]
    #expect(refusal?["code"] as? String == "file_channel_missing", "named by its code")
  }
}
