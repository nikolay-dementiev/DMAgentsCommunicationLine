import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import AgentMailKit
import AgentMailTestSupport
import CryptoKit
import Foundation
import Testing

@Suite struct RetireToolTests {
  private func retire(
    _ family: RealFamily, terminal: any Terminal = ScriptedTerminal(answers: ["fam"]),
    clock: any WallClock = ManualClock(10_000_000_000), extra: [String] = ["--json"]
  ) async throws -> KitResult {
    try family.writeScripts()
    var dependencies = KitDependencies.live
    dependencies.terminal = terminal
    dependencies.clock = clock
    return await KitMain.execute(
      tool: .retire,
      arguments: ["fam", "--settings-dir", family.folder.file("settings")] + patientChannels
        + extra,
      environment: [:], dependencies: dependencies)
  }

  private func refusals(_ result: KitResult) throws -> [String] {
    let doc = try #require(
      try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
      "stdout is JSON: \(result.stdout) \(result.stderr)")
    return (doc["refusals"] as? [[String: Any]] ?? []).compactMap { $0["code"] as? String }
  }

  /// A family that passes every check: both agents on commline, no mail waiting, a mailbox that
  /// has been quiet for a long time.
  private func readyFamily() async throws -> RealFamily {
    let family = try await RealFamily()
    family.setModes("commline")
    let mailbox = family.folder.write("box/MAILBOX.md", "# empty archive\n")
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: mailbox)
    return family
  }

  private func sha(_ path: String) -> String {
    SHA256.hash(data: (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data())
      .map { String(format: "%02x", $0) }.joined()
  }

  /// Types the family name, but only after something happened while the question was open.
  private struct SlowTerminal: Terminal {
    let meanwhile: @Sendable () -> Void
    var isInteractive: Bool { true }
    func ask(_ prompt: String) -> String? {
      meanwhile()
      return "fam"
    }
  }

  @Test func mailThatArrivesWhileTheQuestionIsOpenStopsTheRetirement() async throws {
    let family = try await readyFamily()
    let path = family.folder.file("box/MAILBOX.md")
    let terminal = SlowTerminal {
      let entry = "## 2026-12-02 09:30 [BETA -> ALPHA: INFO] Late\n\nbody\n"
      let before = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
      try? (before + entry).write(toFile: path, atomically: true, encoding: .utf8)
    }

    let result = try await retire(family, terminal: terminal)

    #expect(result.status == 3, "refused: \(result.stdout) \(result.stderr)")
    #expect(try refusals(result).contains("unhandled_file_entry"), "the late entry is seen")
  }

  // MARK: - Refusals

  @Test func anAgentThatIsNotOnCommlineBlocksTheRetirement() async throws {
    let family = try await readyFamily()
    family.setModes("dual")
    let result = try await retire(family)
    #expect(result.status == 3, "refused")
    #expect(try refusals(result).contains("not_on_commline"), "named by its code")
  }

  @Test func anOutboxThatCannotBeListedBlocksTheRetirementAndNamesThePath() async throws {
    let family = try await readyFamily()
    let outbox = family.folder.file("state/alice/outbox")
    try FileManager.default.createDirectory(atPath: outbox, withIntermediateDirectories: true)
    family.folder.write("state/alice/outbox/\(RealFamily.id1).json", "{}")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: outbox)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: outbox)
    }

    let result = try await retire(family)

    #expect(result.status == 3, "refused, not passed as quiet: \(result.stdout) \(result.stderr)")
    #expect(try refusals(result).contains("activity_unreadable"), "named by its code")
    let document = try #require(
      try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
      "stdout is JSON: \(result.stdout)")
    let details = (document["refusals"] as? [[String: Any]] ?? []).compactMap {
      $0["detail"] as? String
    }
    #expect(
      details.contains { $0.contains("state/alice/outbox") },
      "the path is named in the detail: \(details)")
  }

  @Test func anUnreadableMailboxRefusesWithTheCauseInTheDetail() async throws {
    let family = try await readyFamily()
    let mailbox = family.folder.file("box/MAILBOX.md")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: mailbox)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mailbox)
    }

    let result = try await retire(family)

    #expect(result.status == 3, "refused: \(result.stdout) \(result.stderr)")
    let document = try #require(
      try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
      "stdout is JSON: \(result.stdout)")
    let details = (document["refusals"] as? [[String: Any]] ?? [])
      .filter { $0["code"] as? String == "file_unreadable" }.compactMap { $0["detail"] as? String }
    #expect(!details.isEmpty, "file_unreadable is reported: \(result.stdout)")
    #expect(
      details.contains { $0.contains("MAILBOX.md") },
      "the cause names the unreadable path: \(details)")
  }

  @Test func aFamilyWithNoOutboxFolderStillRetiresWhenQuiet() async throws {
    let family = try await readyFamily()

    let result = try await retire(family)

    #expect(try refusals(result).isEmpty, "an absent outbox is no activity: \(result.stdout)")
  }

  @Test func anUnhandledFileEntryBlocksTheRetirement() async throws {
    let family = try await readyFamily()
    family.folder.write(
      "box/MAILBOX.md",
      "## 2026-12-02 09:25 [ALPHA -> BETA: INFO] Hello\nMail-Id: \(RealFamily.id1) route=file\n\nB\n"
    )
    let mailbox = family.folder.file("box/MAILBOX.md")
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: mailbox)
    let result = try await retire(family)
    #expect(result.status == 3, "refused")
    #expect(try refusals(result) == ["unhandled_file_entry"], "only that check fails")
  }

  @Test func aLedgerCopyThatCommlineStillHoldsBlocksTheRetirement() async throws {
    let family = try await readyFamily()
    try await family.send(RealFamily.id1, file: false)
    try JSONLLedger(
      path: "\(family.folder.path)/state/bob/ledger.jsonl",
      lockPath: "\(family.folder.path)/state/bob/ledger.lock"
    ).markHandled(ItemKey(mailID: RealFamily.id1))
    let result = try await retire(family)
    #expect(result.status == 3, "refused")
    #expect(try refusals(result) == ["unacknowledged_copy"], "the ack is not finished")
  }

  @Test func anUnreachableCommlineIsARefusalListedWithTheOtherChecks() async throws {
    let family = try await readyFamily()
    family.setModes("file")
    await family.service.stop()
    let result = try await retire(family)
    #expect(result.status == 3, "a refusal, not a failure: \(result.stdout) \(result.stderr)")
    let codes = try refusals(result)
    #expect(codes.contains("not_on_commline"), "the checks that could run are still listed")
    #expect(codes.contains("commline_unreadable"), "the copies that could not be counted block")
  }

  @Test func aWriteInsideTheQuietWindowBlocksTheRetirement() async throws {
    let family = try await readyFamily()
    let mailbox = family.folder.file("box/MAILBOX.md")
    let writtenAt = 5_000_000_000.0
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: writtenAt / 1000)], ofItemAtPath: mailbox)
    let inside = try await retire(family, clock: ManualClock(Int64(writtenAt) + 599_999))
    #expect(inside.status == 3, "599.999 s after the write is still inside the window")
    #expect(try refusals(inside) == ["quiet_window"], "named by its code")
    let edge = try await retire(
      family, terminal: ScriptedTerminal(answers: ["no"]),
      clock: ManualClock(Int64(writtenAt) + 600_000))
    #expect(try !refusals(edge).contains("quiet_window"), "exactly the window later is quiet")
  }

  @Test func anOutboxRecordInsideTheWindowBlocksTheRetirement() async throws {
    let family = try await readyFamily()
    let record = "\(family.folder.path)/state/alice/outbox/\(RealFamily.id1).json"
    try FileManager.default.createDirectory(
      atPath: "\(family.folder.path)/state/alice/outbox", withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: URL(fileURLWithPath: record))
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 9_999_999)], ofItemAtPath: record)
    let result = try await retire(family, clock: ManualClock(10_000_000_000))
    #expect(try refusals(result) == ["quiet_window"], "a recent send counts as a write")
  }

  @Test func everyFailingCheckIsListedNotOnlyTheFirst() async throws {
    let family = try await readyFamily()
    family.setModes("dual")
    family.folder.write(
      "box/MAILBOX.md",
      "## 2026-12-02 09:25 [ALPHA -> BETA: INFO] Hello\nMail-Id: \(RealFamily.id1) route=file\n\nB\n"
    )
    let result = try await retire(family, clock: ManualClock(1_000_000))
    let codes = try refusals(result)
    #expect(codes.contains("not_on_commline"), "the mode is listed")
    #expect(codes.contains("unhandled_file_entry"), "the unhandled entry is listed")
    #expect(codes.contains("quiet_window"), "the recent write is listed")
  }

  @Test func withoutATerminalNothingIsCheckedAndNothingChanges() async throws {
    let family = try await readyFamily()
    let result = try await retire(family, terminal: ScriptedTerminal(interactive: false))
    #expect(result.status == 3, "refused")
    #expect(try refusals(result) == ["no_terminal"], "only the missing terminal is named")
  }

  @Test func anUnknownFamilyIsAUsageError() async throws {
    let family = try await readyFamily()
    try family.writeScripts()
    var dependencies = KitDependencies.live
    dependencies.terminal = ScriptedTerminal(answers: ["ghost"])
    let result = await KitMain.execute(
      tool: .retire,
      arguments: ["ghost", "--settings-dir", family.folder.file("settings")] + patientChannels,
      environment: [:], dependencies: dependencies)
    #expect(result.status == 2, "usage")
  }

  // MARK: - The retirement

  @Test(arguments: ["yes", "FAM", "", "fam please"])
  func onlyTheFamilyNameConfirms(answer: String) async throws {
    let family = try await readyFamily()
    try family.writeScripts()
    let before = try Data(
      contentsOf: URL(fileURLWithPath: family.folder.file("settings/agents_settings.json")))
    let result = try await retire(family, terminal: ScriptedTerminal(answers: [answer]))
    #expect(result.status == 3, "declined is a refusal")
    #expect(
      try Data(
        contentsOf: URL(fileURLWithPath: family.folder.file("settings/agents_settings.json")))
        == before, "the master is untouched")
  }

  @Test func aRetirementRemovesTheFileChannelsAndKeepsTheArchive() async throws {
    let family = try await readyFamily()
    family.folder.write("box/ALPHA.seen", "1\n")
    family.folder.write("box/BETA.seen", "1\n")
    let mailbox = family.folder.file("box/MAILBOX.md")
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: mailbox)
    let archive = sha(mailbox)
    let cursors = [
      sha(family.folder.file("box/ALPHA.seen")), sha(family.folder.file("box/BETA.seen")),
    ]
    let result = try await retire(family)
    #expect(result.status == 0, "done: \(result.stderr) \(result.stdout)")
    let master = try MasterFile.parse(
      Data(contentsOf: URL(fileURLWithPath: family.folder.file("settings/agents_settings.json"))))
    #expect(master.families["fam"]?.retired == true, "the family is retired")
    #expect(master.agents.values.allSatisfy { $0.file == nil }, "no agent has a file channel")
    #expect(master.agents.values.allSatisfy { $0.mode == .commline }, "all stay on commline")
    #expect(sha(mailbox) == archive, "the mailbox is the archive, byte for byte")
    #expect(
      [sha(family.folder.file("box/ALPHA.seen")), sha(family.folder.file("box/BETA.seen"))]
        == cursors,
      "the cursors are untouched")
    let log =
      (try? String(contentsOfFile: family.folder.file("settings/flips.log"), encoding: .utf8)) ?? ""
    #expect(log.split(separator: "\n").count >= 3, "one line for the family and one per agent")
    let doc = try #require(
      try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any], "JSON")
    #expect(doc["agents_changed"] as? [String] == ["alice", "bob"], "both agents are named")
    // The agents' own scripts now print no file channel.
    let flip = await KitMain.execute(
      tool: .flip,
      arguments: ["bob", "file", "--settings-dir", family.folder.file("settings"), "--json"]
        + patientChannels,
      environment: [:],
      dependencies: {
        var dependencies = KitDependencies.live
        dependencies.terminal = ScriptedTerminal()
        return dependencies
      }())
    #expect(flip.status == 3, "a retired family cannot go back to file")
  }

  @Test func aRetirementWhoseReadBackFailsRestoresTheMaster() async throws {
    let family = try await readyFamily()
    try family.writeScripts()
    try FileManager.default.removeItem(
      atPath: family.folder.file("settings/agents_settings_bob.sh"))
    let before = try Data(
      contentsOf: URL(fileURLWithPath: family.folder.file("settings/agents_settings.json")))
    var dependencies = KitDependencies.live
    dependencies.terminal = ScriptedTerminal(answers: ["fam"])
    dependencies.clock = ManualClock(10_000_000_000)
    let result = await KitMain.execute(
      tool: .retire,
      arguments: ["fam", "--settings-dir", family.folder.file("settings")] + patientChannels,
      environment: [:], dependencies: dependencies)
    #expect(result.status == 1, "failed, not refused: \(result.stdout)")
    #expect(
      try Data(
        contentsOf: URL(fileURLWithPath: family.folder.file("settings/agents_settings.json")))
        == before, "the previous master is back")
  }
}
