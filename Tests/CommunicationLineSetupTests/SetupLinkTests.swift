import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import CryptoKit
import Foundation
import Testing

private final class Prompt: ConsentPrompt, @unchecked Sendable {
  var isInteractive = true
  var answer: String? = "y"
  /// What happens while the question stands.
  var meanwhile: () throws -> Void = {}
  private(set) var questions: [String] = []

  func ask(_ question: String) -> String? {
    questions.append(question)
    do { try meanwhile() } catch { return "the question failed: \(error)" }
    return answer
  }
}

/// A writer that stops once, as a cut run does, and otherwise writes.
private final class Cut: PersonFiles, @unchecked Sendable {
  var failures = 0
  private(set) var temporaries: [String] = []

  func write(_ data: Data, to path: String, over expected: Data?, temporary: String) throws {
    temporaries.append(temporary)
    if failures > 0 {
      failures -= 1
      throw PersonFileWriter.Failure.unwritable(path, "cut")
    }
    try PersonFileWriter().write(data, to: path, over: expected, temporary: temporary)
  }
}

/// A writer cut off after the exchange: the file holds the new bytes and the old bytes still
/// lie beside it.
private final class CutAfterExchange: PersonFiles, @unchecked Sendable {
  func write(_ data: Data, to path: String, over expected: Data?, temporary: String) throws {
    let beside = (path as NSString).deletingLastPathComponent + "/" + temporary
    try (expected ?? Data()).write(to: URL(fileURLWithPath: beside))
    try data.write(to: URL(fileURLWithPath: path))
    throw PersonFileWriter.Failure.unwritable(path, "cut")
  }
}

/// A home with a plan that was applied: two agents on commline, each with an instruction file.
private struct World {
  let fixture: SetupFixture
  let writerFile: URL
  let readerFile: URL
  let planData: Data
  let planPath = "/tmp/plan.json"
  let prompt = Prompt()

  init(applied: Bool = true, channel: String = "commline") throws {
    fixture = try SetupFixture()
    writerFile = fixture.home.appendingPathComponent("work/writer/CLAUDE.local.md")
    readerFile = fixture.home.appendingPathComponent("work/reader/CLAUDE.local.md")
    for file in [writerFile, readerFile] {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    let answers =
      #"{"version":1,"channel":"\#(channel)","mailbox_folder":"\#(fixture.home.path)/boxes","#
      + #""groups":[{"name":"demo","agents":["#
      + #"{"name":"writer","client":"claude-code","folder":"/tmp/p","instruction_file":"\#(writerFile.path)"},"#
      + #"{"name":"reader","client":"claude-code","folder":"/tmp/q","instruction_file":"\#(readerFile.path)"}]}]}"#
    let data = Data(answers.utf8)
    let report = SetupDiscovery(
      home: fixture.home, userID: 501, launchd: fixture.launchd,
      system: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
      walkLimit: 10_000
    ).run(DiscoveryRequest(projects: [], mailboxes: []))
    let plan = try SetupPlanner(home: fixture.home, discovery: report)
      .plan(
        SetupAnswers.parse(data), data: data, existing: ExistingAccess(), planPath: "/tmp/plan.json"
      )
    planData = try WireCoding.encode(plan.jsonValue)
    if applied {
      let journal = try ApplyJournal.open(planSHA256: plan.sha256, home: fixture.home)
      var ids: [String] = []
      for (index, step) in plan.steps.enumerated() {
        let id = "step-\(index + 1)"
        try journal.start(id, writes: step.writes)
        let made = step.arguments.starts(with: ["agent", "add"]) ? "principal-\(index + 1)" : nil
        if let made { ids.append(made) }
        try journal.done(id, writes: step.writes, made: made)
      }
      try journal.finish()
      for id in ids {
        let instructions = fixture.layout.storeFolder.appendingPathComponent("agents/\(id).md")
        try fixture.write("instructions\n", to: instructions)
      }
    }
  }

  func link(
    files: any PersonFiles = PersonFileWriter(), tracked: Bool = false, print: Bool = false,
    otherHome: Bool = false
  ) throws -> SetupLink.Outcome {
    try SetupLink(
      home: fixture.home, otherHome: otherHome, prompt: prompt, writer: files,
      target: LinkTarget(home: fixture.home, tracking: NeverTracked()), clean: { $0 }
    ).run(planData, path: planPath, print: print)
  }

  func text(_ file: URL) -> String? { try? String(contentsOf: file, encoding: .utf8) }

  /// Every file under the home with its hash, so that a run can be compared byte for byte.
  func tree() -> [String: String] {
    var found: [String: String] = [:]
    let root = fixture.root.path
    let walker = FileManager.default.enumerator(atPath: root)
    while let name = walker?.nextObject() as? String {
      let path = root + "/" + name
      var isFolder: ObjCBool = false
      guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder),
        !isFolder.boolValue
      else { continue }
      found[name] = (try? Data(contentsOf: URL(fileURLWithPath: path))).map {
        SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined()
      }
    }
    return found
  }
}

private struct NeverTracked: TrackingProbe {
  func state(of path: String) -> TrackingState { .free }
}

struct SetupLinkTests {
  private func refusal(_ work: () throws -> some Any) -> String? {
    do {
      _ = try work()
      return nil
    } catch let refused as ApplyRefused {
      return refused.code
    } catch let stopped as ApplyIncomplete {
      return "incomplete: \(stopped.reason)"
    } catch {
      return "\(error)"
    }
  }

  @Test func test_linkingAddsOneSectionToEachFile_andNothingElseChanges() throws {
    let world = try World()
    try world.fixture.write("my notes\n", to: world.writerFile, mode: 0o644)
    let before = world.tree()

    let outcome = try world.link()

    #expect(
      outcome == .linked([world.writerFile.path, world.readerFile.path]), "both, in plan order")
    let written = try #require(world.text(world.writerFile))
    #expect(written.hasPrefix("my notes\n\n<!-- commline-mail:begin -->\n"), "after the old bytes")
    #expect(written.contains("principal-2.md"), "where the instructions of this agent are")
    #expect(world.text(world.readerFile)?.contains("principal-3.md") == true, "and of the other")
    let after = world.tree()
    let changed = Set(after.keys).union(before.keys).filter { after[$0] != before[$0] }
    #expect(
      changed.filter { !$0.contains("/setup/") }.count == 2,
      "only the two files, and the record of the run")
    let mode =
      try FileManager.default.attributesOfItem(atPath: world.writerFile.path)[
        .posixPermissions] as? Int
    #expect(mode == 0o644, "the mode of the file the person had")
  }

  @Test func test_theQuestion_showsEveryLineThatIsAdded() throws {
    let world = try World()

    _ = try world.link()

    let question = try #require(world.prompt.questions.first)
    #expect(question.contains("new     "), "a file that does not exist yet is said to be new")
    #expect(question.contains("<!-- commline-mail:end -->"), "the whole section is shown")
    #expect(question.hasSuffix("Add these lines? [y/N] "), "one question")
  }

  @Test(arguments: [nil, "n", "", "maybe"] as [String?])
  func test_anythingButYes_changesNothing(answer: String?) throws {
    let world = try World()
    world.prompt.answer = answer
    let before = world.tree()

    #expect(refusal { try world.link() } == "declined", "stopped")

    #expect(world.tree() == before, "not a byte moved, not even a record")
  }

  @Test func test_withoutATerminal_nothingIsAsked_andNothingIsChanged() throws {
    let world = try World()
    world.prompt.isInteractive = false
    let before = world.tree()

    #expect(refusal { try world.link() } == "no_terminal", "a person answers it")

    #expect(world.tree() == before, "nothing moved")
    #expect(world.prompt.questions.isEmpty, "nobody was asked")
  }

  @Test func test_print_writesNothing_andNeedsNoTerminal() throws {
    let world = try World()
    world.prompt.isInteractive = false
    let before = world.tree()

    let outcome = try world.link(print: true)

    guard case .printed(let lines) = outcome else {
      Issue.record("it prints")
      return
    }
    #expect(lines.contains(world.writerFile.path), "the file each section goes to")
    #expect(lines.contains("<!-- commline-mail:begin -->"), "and the section")
    #expect(world.tree() == before, "nothing moved")
  }

  @Test func test_aSecondRun_findsItDone_andAsksNothing() throws {
    let world = try World()
    _ = try world.link()
    let once = world.tree()
    world.prompt.isInteractive = false

    let outcome = try world.link()

    #expect(outcome == .alreadyLinked, "nothing to add")
    #expect(world.tree() == once, "nothing moved")
  }

  @Test func test_aFileThatChangesWhileTheQuestionStands_isNotWritten_andNeitherIsTheOther() throws
  {
    let world = try World()
    try world.fixture.write("mine\n", to: world.writerFile)
    world.prompt.meanwhile = {
      try world.fixture.write("mine, edited\n", to: world.writerFile)
    }
    let before = world.tree()

    #expect(
      refusal { try world.link() } == "target_changed", "the lines shown are not what is there")

    let edited = "fixture-home/work/writer/CLAUDE.local.md"
    #expect(world.text(world.writerFile) == "mine, edited\n", "the edit of the person stands")
    #expect(
      world.tree().filter { $0.key != edited } == before.filter { $0.key != edited },
      "no other file was written, and no record was begun")
  }

  @Test func test_aPlanThatWasUndoneWhileTheQuestionStood_isNotLinked() throws {
    let world = try World()
    let folder = world.fixture.layout.supportFolder.appendingPathComponent("setup")
    world.prompt.meanwhile = {
      for name in try FileManager.default.contentsOfDirectory(atPath: folder.path)
      where name.hasSuffix(".jsonl") {
        try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
      }
    }

    #expect(refusal { try world.link() } == "not_applied", "the run it belongs to is gone")

    #expect(world.text(world.writerFile) == nil, "nothing was written")
  }

  @Test func test_oneRefusedFile_refusesTheRun() throws {
    let world = try World()
    try world.fixture.write("mine\n", to: world.readerFile, mode: 0o666)
    let before = world.tree()

    #expect(refusal { try world.link() } == "target_writable", "named by its reason")

    #expect(world.tree() == before, "the other file was not written either")
    #expect(world.prompt.questions.isEmpty, "and nobody was asked about it")
  }

  @Test func test_aSectionWithOtherWords_isNotOverwritten() throws {
    let world = try World()
    try world.fixture.write("<!-- commline-mail:begin -->\nmine\n", to: world.readerFile)

    #expect(refusal { try world.link() } == "block_differs", "it is not ours to replace")
  }

  @Test func test_beforeApply_thereIsNothingToLink() throws {
    let world = try World(applied: false)

    #expect(refusal { try world.link() } == "not_applied", "run apply first")
  }

  @Test func test_aCutRun_goesOn_andLeavesOneSection() throws {
    let world = try World()
    try world.fixture.write("mine\n", to: world.writerFile)
    let cut = Cut()
    cut.failures = 1

    let stopped = refusal { try world.link(files: cut) }
    #expect(stopped?.hasPrefix("incomplete") == true, "stopped, and said so")
    #expect(world.text(world.writerFile) == "mine\n", "the file is as it was")
    let outcome = try world.link(files: cut)

    #expect(outcome == .linked([world.writerFile.path, world.readerFile.path]), "both now")
    let text = try #require(world.text(world.writerFile))
    #expect(text.components(separatedBy: "commline-mail:begin").count == 2, "one section")
    #expect(Set(cut.temporaries).count == 3, "each write has a name of its own")
  }

  @Test func test_oldBytesLeftBesideTheFileByACutRun_areRemovedOnTheNextRun() throws {
    let world = try World()
    try world.fixture.write("my private notes\n", to: world.writerFile)

    let stopped = refusal { try world.link(files: CutAfterExchange()) }
    #expect(stopped?.hasPrefix("incomplete") == true, "stopped, and said so")
    let folder = world.writerFile.deletingLastPathComponent().path
    let leftBefore = try FileManager.default.contentsOfDirectory(atPath: folder).filter {
      $0.hasSuffix(".tmp")
    }
    #expect(leftBefore.count == 1, "the old bytes lie beside the file")
    world.prompt.isInteractive = false
    _ = try? world.link()

    let left = try FileManager.default.contentsOfDirectory(atPath: folder).filter {
      $0.hasSuffix(".tmp")
    }
    #expect(left.isEmpty, "no copy of the old bytes is kept once the run is taken up again")
  }

  @Test func test_aLeftoverThatHoldsSomethingElse_isKeptAndNamed() throws {
    let world = try World()
    try world.fixture.write("my private notes\n", to: world.writerFile)
    _ = refusal { try world.link(files: CutAfterExchange()) }
    let folder = world.writerFile.deletingLastPathComponent()
    let name = try #require(
      try FileManager.default.contentsOfDirectory(atPath: folder.path).first {
        $0.hasSuffix(".tmp")
      })
    // The client saved between the two exchanges: the newer bytes are beside the file.
    try Data("saved by the client\n".utf8).write(to: folder.appendingPathComponent(name))
    world.prompt.isInteractive = false

    let said = refusal { try world.link() }

    #expect(
      said?.contains("may hold your last change") == true, "named: \(String(describing: said))")
    #expect(
      try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        == "saved by the client\n", "the only copy is not deleted")
  }

  @Test func test_aFileEditedAfterACutRun_isNotWritten() throws {
    let world = try World()
    try world.fixture.write("mine\n", to: world.writerFile)
    let cut = Cut()
    cut.failures = 1
    _ = refusal { try world.link(files: cut) }
    try world.fixture.write("mine, and more\n", to: world.writerFile)

    #expect(
      refusal { try world.link(files: cut) } == "record_differs", "the record knows another file")

    #expect(world.text(world.writerFile) == "mine, and more\n", "left as the person has it")
  }

  @Test func test_theRecord_holdsTheBytesAndBothHashesBeforeTheWrite() throws {
    let world = try World()
    try world.fixture.write("mine\n", to: world.writerFile)
    let cut = Cut()
    cut.failures = 1
    _ = refusal { try world.link(files: cut) }

    let record = try LinkJournal.read(
      planSHA256: SavedPlanName.of(world.planData), home: world.fixture.home)

    let intent = try #require(record.intents[world.writerFile.path])
    #expect(
      String(decoding: intent.added, as: UTF8.self).hasPrefix("\n<!-- commline-mail:begin -->"),
      "the exact bytes")
    #expect(intent.before.count == 64, "the hash of the file as it was")
    #expect(intent.after.count == 64 && intent.after != intent.before, "and as it will be")
    #expect(intent.temporary.hasSuffix(".tmp"), "the name of the file beside it")
    #expect(record.done.isEmpty, "nothing ended")
  }
}

private enum SavedPlanName {
  static func of(_ data: Data) throws -> String {
    try SavedPlan(data).sha256
  }
}

extension SetupLinkTests {
  @Test func test_ofAnotherHome_theCommandToRunFirstNamesIt() throws {
    let world = try World(applied: false)

    let refusal = #expect(throws: ApplyRefused.self) { try world.link(otherHome: true) }

    #expect(
      refusal?.reason.contains("`commline setup apply --home \(world.fixture.home.path)`") == true,
      "\(String(describing: refusal))")
  }
}
