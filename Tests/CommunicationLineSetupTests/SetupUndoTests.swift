import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation
import Testing

private struct Untracked: TrackingProbe {
  func state(of path: String) -> TrackingState { .free }
}

/// Stands for `mail-settings apply` with remove steps, and for uninstall.
private final class Remover: UndoRunner {
  let fixture: SetupFixture
  private(set) var calls: [String] = []
  private(set) var removed: [String] = []
  /// Agents the mail tool keeps, as it does for one with mail waiting.
  var keeps: Set<String> = []

  init(_ fixture: SetupFixture) { self.fixture = fixture }

  func mailSettings(
    planFile: String, sha256: String, settingsFolder: String, bindings: [String]
  ) throws -> Int32 {
    calls.append("mail")
    let plan =
      try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: planFile)))
      as? [String: Any]
    let names = (plan?["steps"] as? [[String: Any]] ?? []).compactMap {
      ($0["arguments"] as? [String])?.dropFirst().first
    }
    removed = names.filter { !keeps.contains($0) }
    let agents = names.filter(keeps.contains).map { "\"\($0)\":{}" }.joined(separator: ",")
    try fixture.write(
      "{\"version\":1,\"families\":{},\"agents\":{\(agents)}}",
      to: URL(fileURLWithPath: settingsFolder + "/agents_settings.json"))
    return 0
  }

  func uninstall() throws {
    calls.append("uninstall")
    try FileManager.default.removeItem(at: fixture.layout.manifestURL)
    try FileManager.default.removeItem(at: MailLayout(home: fixture.home).manifestURL)
  }
}

/// A home where the plan was applied and linked. The fake mail tool of apply writes a master that
/// lists nobody, so the master with both agents is written here.
private struct Done {
  let world: CommlineWorld
  let remover: Remover
  let prompt = ApplyFakePrompt()
  let writerFile: URL
  let readerFile: URL

  /// With `loses`, apply stops at that operation and nothing is linked.
  init(writerHad: String? = "my notes\n", loses: String? = nil) throws {
    world = try CommlineWorld(linked: true)
    remover = Remover(world.fixture)
    let home = world.fixture.home
    writerFile = home.appendingPathComponent("work/writer/CLAUDE.local.md")
    readerFile = home.appendingPathComponent("work/reader/CLAUDE.local.md")
    if let writerHad { try world.fixture.write(writerHad, to: writerFile, mode: 0o644) }
    world.store.loses = loses
    if loses == nil {
      _ = try world.apply()
    } else {
      #expect(throws: ApplyIncomplete.self) { try world.apply() }
      return
    }
    for id in ["p1", "p2"] {
      try world.fixture.write(
        "instructions\n",
        to: world.fixture.layout.storeFolder.appendingPathComponent("agents/\(id).md"))
    }
    try world.fixture.write(
      #"{"version":1,"families":{},"agents":{"writer":{},"reader":{}}}"#,
      to: home.appendingPathComponent(".config/agent-mail/agents_settings.json"))
    _ = try SetupLink(
      home: home, prompt: ApplyFakePrompt(),
      target: LinkTarget(home: home, tracking: Untracked()), clean: { $0 }
    ).run(world.planData, path: "/tmp/plan.json", print: false)
  }

  func undo(dryRun: Bool = false) throws -> SetupUndo.Outcome {
    let store = world.store
    return try SetupUndo(
      home: world.fixture.home, prompt: prompt, runner: remover, connect: { _ in store },
      ownerToken: { "owner-credential" }, clean: { $0 }
    ).run(world.planData, dryRun: dryRun)
  }

  func text(_ file: URL) -> String? { try? String(contentsOf: file, encoding: .utf8) }
  func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

  var commandFile: URL {
    world.fixture.home.appendingPathComponent(".claude/commands/commline-writer.md")
  }

  var records: [String] {
    let folder = world.fixture.layout.supportFolder.appendingPathComponent("setup")
    return (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
  }

  var liveGrants: Int { world.store.grants.filter { $0["revoked"] != .bool(true) }.count }
}

struct SetupUndoTests {
  @Test func test_undo_takesBackEverythingTheRunMade() throws {
    let done = try Done()

    let outcome = try done.undo()

    #expect(outcome == .undone(kept: []), "nothing was in the way")
    #expect(done.text(done.writerFile) == "my notes\n", "the bytes the person had")
    #expect(!done.exists(done.readerFile), "the file the run made is gone")
    #expect(done.remover.removed == ["writer", "reader"], "out of the mail settings")
    #expect(done.liveGrants == 0, "the grant is revoked")
    #expect(done.world.enabled == [], "both agents are disabled")
    #expect(!done.exists(done.commandFile), "the command file is gone")
    #expect(done.remover.calls == ["mail", "uninstall"], "the programs the run installed")
    #expect(done.records.contains { $0.hasSuffix(".undone-1.jsonl") }, "the record is put away")
    #expect(done.prompt.asked.count == 1, "one question")
  }

  @Test func test_theScreen_saysWhatWillBeDone_inPlainWords() throws {
    let done = try Done()

    _ = try done.undo()

    let screen = try #require(done.prompt.asked.first)
    #expect(
      screen.contains("Remove the mail section from ~/work/writer/CLAUDE.local.md"), "\(screen)")
    #expect(screen.contains("delete ~/work/reader/CLAUDE.local.md."), "\(screen)")
    #expect(screen.contains(#"Stop "reader" reading the mail of "writer"."#), "\(screen)")
    #expect(screen.contains("The mail database and all mail stay on this Mac."), "\(screen)")
    #expect(screen.hasSuffix("Undo? [y/N] "), "one question")
  }

  @Test func test_dryRun_asksNothing_andChangesNothing() throws {
    let done = try Done()
    let text = done.text(done.writerFile)

    let outcome = try done.undo(dryRun: true)

    guard case .planned(let lines) = outcome else {
      Issue.record("it says what it would do: \(outcome)")
      return
    }
    #expect(lines.contains("This will:"), "the screen")
    #expect(done.prompt.asked.isEmpty, "no question")
    #expect(done.text(done.writerFile) == text, "nothing changed")
    #expect(done.remover.calls.isEmpty, "no program was run")
    #expect(done.liveGrants == 1, "the grant stands")
  }

  @Test func test_withoutYes_nothingIsChanged() throws {
    let done = try Done()
    done.prompt.answer = "n"
    let text = done.text(done.writerFile)

    let refused = #expect(throws: ApplyRefused.self) { try done.undo() }

    #expect(refused?.code == "declined", "stopped")
    #expect(done.text(done.writerFile) == text, "the file stands")
    #expect(done.remover.calls.isEmpty, "no program was run")
    #expect(done.world.enabled == ["writer", "reader"], "both agents stand")
  }

  @Test func test_anEditedFile_keepsTheEdit_andOnlyOurSectionGoes() throws {
    let done = try Done()
    let edited = (done.text(done.writerFile) ?? "") + "\nadded later\n"
    try done.world.fixture.write(edited, to: done.writerFile)

    let outcome = try done.undo()

    #expect(outcome == .undone(kept: []), "the section was whole, so it went")
    #expect(done.text(done.writerFile) == "my notes\n\nadded later\n", "the edit stays")
  }

  @Test func test_anEditedSection_isKeptAndNamed() throws {
    let done = try Done()
    let edited = (done.text(done.writerFile) ?? "").replacingOccurrences(
      of: "## Mail", with: "## My mail")
    try done.world.fixture.write(edited, to: done.writerFile)

    let outcome = try done.undo()

    guard case .undone(let kept) = outcome else {
      Issue.record("done with one thing kept: \(outcome)")
      return
    }
    #expect(kept.contains { $0.contains(done.writerFile.path) }, "named: \(kept)")
    #expect(done.text(done.writerFile) == edited, "not touched")
  }

  @Test func test_aSectionThatIsThereTwice_isKept() throws {
    let done = try Done()
    let once = done.text(done.writerFile) ?? ""
    let twice = once + once.dropFirst("my notes\n".count)
    try done.world.fixture.write(twice, to: done.writerFile)

    _ = try done.undo()

    #expect(done.text(done.writerFile) == twice, "which one is ours cannot be told")
  }

  @Test func test_anAgentTheMailToolKeeps_keepsItsPrincipalAndThePrograms() throws {
    let done = try Done()
    done.remover.keeps = ["writer"]

    let outcome = try done.undo()

    guard case .undone(let kept) = outcome else {
      Issue.record("done with things kept: \(outcome)")
      return
    }
    #expect(done.world.enabled == ["writer"], "its principal stands, the other is disabled")
    #expect(done.exists(done.commandFile), "and its command file")
    #expect(!done.remover.calls.contains("uninstall"), "the programs stay")
    #expect(kept.contains { $0.contains("programs") }, "and said: \(kept)")
  }

  @Test func test_whatTheRunDidNotMake_isNotTouched() throws {
    let done = try Done()
    done.world.store.principals.append(.init(id: "p9", family: "other", name: "stranger"))
    done.world.store.grants.append([
      "id": .integer(9), "reader_kind": .string("principal"), "reader": .string("p9"),
      "target_kind": .string("principal"), "target": .string("p1"),
    ])
    done.world.store.rules.append(("other", "demo"))

    let outcome = try done.undo()

    #expect(done.world.enabled == ["stranger"], "someone else's agent stays enabled")
    #expect(done.liveGrants == 1, "and their grant")
    #expect(done.world.store.rules.count == 1, "and their rule")
    #expect(!done.remover.calls.contains("uninstall"), "they use the programs")
    guard case .undone(let kept) = outcome else {
      Issue.record("done, with the programs kept: \(outcome)")
      return
    }
    #expect(!kept.isEmpty, "which is said")
  }

  @Test func test_aHookOrBinding_keepsThePrograms() throws {
    let done = try Done()
    try done.world.fixture.write(
      #"{"hooks":{"Stop":[{"command":"mail-hook"}]}}"#,
      to: done.world.fixture.home.appendingPathComponent(".claude/settings.json"))

    let outcome = try done.undo()

    #expect(!done.remover.calls.contains("uninstall"), "something still names them")
    guard case .undone(let kept) = outcome else {
      Issue.record("done with the programs kept: \(outcome)")
      return
    }
    #expect(kept.contains { $0.contains(".claude/settings.json") }, "named: \(kept)")
  }

  @Test func test_whileSomethingIsKept_theRecordStays_andALaterRunFinishes() throws {
    let done = try Done()
    done.remover.keeps = ["writer"]
    _ = try done.undo()
    #expect(done.records.filter { $0.hasSuffix(".undone-1.jsonl") }.isEmpty, "not put away")

    done.remover.keeps = []
    let outcome = try done.undo()

    #expect(outcome == .undone(kept: []), "the rest is taken back: \(outcome)")
    #expect(done.world.enabled == [], "both agents are disabled now")
  }

  @Test func test_aDryRun_ofOnlyKeptThings_putsNoRecordAway() throws {
    let done = try Done()
    let edited = (done.text(done.writerFile) ?? "").replacingOccurrences(
      of: "## Mail", with: "## My mail")
    try done.world.fixture.write(edited, to: done.writerFile)
    _ = try done.undo()
    let records = done.records.sorted()
    done.prompt.isInteractive = false

    _ = try done.undo(dryRun: true)
    _ = try done.undo()

    #expect(done.records.sorted() == records, "nothing is asked, so nothing is put away")
  }

  @Test func test_withoutTheService_theAgentsAreNamed_andTheRecordStays() throws {
    let done = try Done()
    try FileManager.default.removeItem(at: done.world.fixture.layout.manifestURL)

    let outcome = try done.undo()

    guard case .undone(let kept) = outcome else {
      Issue.record("something is kept: \(outcome)")
      return
    }
    #expect(kept.contains { $0.contains("writer") }, "the agents are named: \(kept)")
    #expect(done.records.filter { $0.hasSuffix(".undone-1.jsonl") }.isEmpty, "not put away")
  }

  @Test func test_anEditedCommandFile_isKept() throws {
    let done = try Done()
    let edited = (done.text(done.commandFile) ?? "") + "my own line\n"
    try done.world.fixture.write(edited, to: done.commandFile)

    _ = try done.undo()

    #expect(done.text(done.commandFile) == edited, "the edit of the person stays")
  }

  @Test func test_whatAStoppedRunLeft_isNamedByItsPrincipalOnTheScreen() throws {
    let done = try Done(loses: "principal.create")

    _ = try done.undo()

    let screen = try #require(done.prompt.asked.first)
    #expect(screen.contains("(principal p1)"), "the person sees which principal goes: \(screen)")
    #expect(done.world.enabled == [], "and it is disabled")
  }

  @Test func test_anAgentTheRunNeverAdded_keepsThePrograms_alsoBeforeAnyMailStep() throws {
    let done = try Done(loses: "credential.issue")
    try done.world.fixture.write(
      #"{"version":1,"families":{},"agents":{"stranger":{}}}"#,
      to: done.world.fixture.home.appendingPathComponent(".config/agent-mail/agents_settings.json"))

    _ = try done.undo()

    #expect(!done.remover.calls.contains("uninstall"), "someone else uses them")
  }

  @Test func test_aRecordOfAnotherHome_isRefused() throws {
    let done = try Done()

    let refused = #expect(throws: ApplyRefused.self) {
      try UndoRecords.planCopy("/elsewhere/setup/abc.jsonl", home: done.world.fixture.home)
    }

    #expect(refused?.code == "another_home", "it is not read as this home's")
  }

  @Test func test_oldBytesACutLinkLeftBesideAFile_goWithTheUndo() throws {
    let done = try Done()
    let link = try #require(done.records.first { $0.hasSuffix(".link.jsonl") })
    let record = done.world.fixture.layout.supportFolder.appendingPathComponent("setup/" + link)
    // Cut off after the exchange: the line that says it was done is not there.
    let lines = try String(contentsOf: record, encoding: .utf8).split(separator: "\n")
    let kept = lines.filter { !$0.contains(#""event":"done""#) }
    try Data((kept.joined(separator: "\n") + "\n").utf8).write(to: record)
    let intent = try #require(
      kept.first { $0.contains(done.writerFile.path.replacingOccurrences(of: "/", with: "\\/")) })
    let entry = try #require(
      try JSONSerialization.jsonObject(with: Data(intent.utf8)) as? [String: Any])
    let beside = done.writerFile.deletingLastPathComponent().appendingPathComponent(
      try #require(entry["temporary"] as? String))
    try Data("my notes\n".utf8).write(to: beside)

    _ = try done.undo()

    #expect(!done.exists(beside), "no copy of the file is left behind")
  }

  @Test func test_aSecondUndo_hasNothingToDo() throws {
    let done = try Done()
    _ = try done.undo()

    #expect(try done.undo() == .nothing, "the record is put away")
    #expect(done.prompt.asked.count == 1, "nobody is asked again")
  }
}
