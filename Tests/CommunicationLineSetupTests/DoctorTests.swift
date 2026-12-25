import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation
import Testing

private struct Untracked: TrackingProbe {
  func state(of path: String) -> TrackingState { .free }
}

/// The programs as they answer on a machine where all is well.
private final class Programs: DoctorPrograms {
  var version = "0.4.0"
  var commline = "0.4.0"
  /// The last message a mailbox round trip sent, and whether reading it is refused.
  private var subject = ""
  var refusesRead = false
  var status = #"{"agents":[{"name":"writer"},{"name":"reader"}],"degraded":[],"findings":[]}"#
  private(set) var calls: [String] = []

  func output(of program: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
    let name = URL(fileURLWithPath: program).lastPathComponent
    calls.append(name + " " + (arguments.first ?? ""))
    if arguments == ["--version"] {
      return (0, "\(name) \(name == "commline" ? commline : version)\n")
    }
    if name == "commline" {
      if arguments.contains("send") { return (0, "message-7\n") }
      return (refusesRead && arguments.contains("read") ? 1 : 0, "")
    }
    if name == "agent-mail" {
      if let at = arguments.firstIndex(of: "--subject") { subject = arguments[at + 1] }
      if arguments.contains("inbox") {
        return (0, #"{"items":[{"key":"key-1","subject":"\#(subject)"}]}"#)
      }
      return (refusesRead && arguments.contains("read") ? 1 : 0, "")
    }
    return (0, status)
  }
}

/// A home where `setup apply` and `link` did their work, with instruction files and hooks.
private struct Well {
  let hooked: Hooked
  let programs = Programs()
  var token: String? = "owner-credential"
  var home: URL { hooked.world.fixture.home }
  var store: CommlineStore { hooked.world.store }

  init(homeName: String = "fixture-home") throws {
    hooked = try Hooked(linked: true, homeName: homeName)
    for name in ["agent-mail", "mail-settings", "mail-status", "mail-hook"] {
      try hooked.world.fixture.write(
        "", to: MailLayout(home: home).binFolder.appendingPathComponent(name), mode: 0o700)
    }
    for url in [
      hooked.world.fixture.layout.clientBinary, hooked.world.fixture.layout.serviceBinary,
    ] {
      try hooked.world.fixture.write("", to: url, mode: 0o700)
    }
    _ = try hooked.link()
    try writeSettings()
  }

  /// The mail settings as `mail-settings apply` leaves them; `principal` is that of `writer`.
  func writeSettings(principal: String = "p1") throws {
    let store = hooked.world.fixture.layout.storeFolder.path
    let entry = { (id: String) in
      #"{"family":"demo","mode":"commline","commline":{"principal_id":"\#(id)","token_file":"\#(store)/agents/\#(id).token"}}"#
    }
    try hooked.world.fixture.write(
      #"{"version":1,"families":{},"agents":{"writer":\#(entry(principal)),"reader":\#(entry("p2"))}}"#,
      to: home.appendingPathComponent(".config/agent-mail/agents_settings.json"))
  }

  func run() throws -> DoctorReport {
    let store = store
    let token = token
    return try Doctor(
      home: home, connect: { _ in store },
      ownerToken: {
        guard let token else { throw CocoaError(.fileNoSuchFile) }
        return token
      }, programs: programs
    ).run()
  }

  func state(_ report: DoctorReport, _ id: String, _ subject: String = "writer")
    -> DoctorCheck.State?
  {
    report.checks.first { $0.id == id && $0.subject == subject }?.state
  }

  func instruction(_ name: String) -> URL {
    home.appendingPathComponent("work/\(name)/CLAUDE.local.md")
  }
}

struct DoctorTests {
  @Test func test_whatWasSetUpAndIsUntouched_isOk() throws {
    let well = try Well()

    let report = try well.run()

    let bad = report.checks.filter { $0.state != .ok }
    #expect(bad.isEmpty, "\(bad)")
    for id in ["agent.principal", "agent.token", "agent.files", "agent.rights", "agent.hook"] {
      #expect(well.state(report, id) == .ok, "\(id)")
    }
    #expect(well.state(report, "agent.instructions") == .ok, "linked and unchanged")
    #expect(report.lines { $0 }.last == "No problem found. Nothing was changed.", "said plainly")
  }

  @Test(arguments: [
    ("program", "programs", "Programs"), ("version", "programs", "Programs"),
    ("disabled", "agent.principal", "writer"), ("tokenMode", "agent.token", "writer"),
    ("grant", "agent.rights", "reader"), ("section", "agent.instructions", "writer"),
    ("marker", "instructions.unknown_marker", "Other files"), ("hookEntry", "agent.hook", "writer"),
    ("binding", "agent.hook", "writer"),
    ("settings", "agent.mail_settings", "writer"),
    ("files", "agent.files", "writer"), ("hooksOff", "agent.hook", "writer"),
    ("drift", "agent.mail_settings", "writer"),
    ("grantExpired", "agent.rights", "reader"), ("grantOfAFamily", "agent.rights", "reader"),
    ("bindingToken", "agent.hook", "writer"), ("bindingStore", "agent.hook", "writer"),
  ])
  func test_eachThingThatIsBroken_isNamed(what: String, id: String, subject: String) throws {
    let well = try Well()
    let fixture = well.hooked.world.fixture
    switch what {
    case "program":
      try FileManager.default.removeItem(
        at: MailLayout(home: well.home).binFolder.appendingPathComponent("agent-mail"))
    case "version": well.programs.version = "0.3.0"
    case "disabled": well.store.principals[0].enabled = false
    case "tokenMode":
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o644],
        ofItemAtPath: fixture.layout.storeFolder.appendingPathComponent("agents/p1.token").path)
    case "grant": well.store.grants = []
    case "grantExpired":
      well.store.grants = well.store.grants.map {
        $0.merging(["expires_at_ms": .integer(1)]) { $1 }
      }
    case "grantOfAFamily":
      well.store.grants = well.store.grants.map {
        $0.merging(["reader_kind": .string("family")]) { $1 }
      }
    case "section": try fixture.write("notes only\n", to: well.instruction("writer"))
    case "bindingToken", "bindingStore":
      let key = what == "bindingToken" ? "token_file" : "store"
      let bindings = well.hooked.hook.bindings
      let text = try String(contentsOf: bindings, encoding: .utf8)
      let changed = text.replacing(
        try Regex("\"\(key)\":\"[^\"]*\""), with: "\"\(key)\":\"/nowhere\"")
      try #require(changed != text, "the line has a \(key)")
      try fixture.write(changed, to: bindings)
    case "marker":
      try fixture.write(
        "<!-- commline-mail:begin -->\n", to: well.home.appendingPathComponent(".claude/CLAUDE.md"))
    case "hookEntry": try fixture.write("{}", to: well.hooked.settings)
    case "binding": try fixture.write(#"{"version":1,"agents":[]}"#, to: well.hooked.hook.bindings)
    case "settings":
      well.programs.status = #"{"agents":[{"name":"reader"}],"degraded":[],"findings":[]}"#
    case "error":
      let at = Int(Date().timeIntervalSince1970 * 1000)
      try fixture.write(
        #"{"at_ms":\#(at),"kind":"wake_channel_failure","detail":"refused"}"# + "\n",
        to: well.home.appendingPathComponent(
          ".local/state/agent-mail/hook-commline/writer/events.jsonl"))
    case "drift": try well.writeSettings(principal: "p9")
    case "files":
      try fixture.write(
        "other words\n",
        to: fixture.layout.storeFolder.appendingPathComponent("agents/p1.md"))
    default:
      try fixture.write(#"{"disableAllHooks":true}"#, to: well.hooked.settings)
    }

    let report = try well.run()

    #expect(well.state(report, id, subject) == .problem, "\(what): \(report.checks)")
    #expect(report.problems >= 1, "so it exits with problems")
  }

  @Test(arguments: [
    ("token", "service", "Service", "agent.principal"),
    ("status", "agent.mail_settings", "writer", ""),
    ("version", "programs", "Programs", ""),
    ("log", "agent.recent_error", "writer", ""),
    ("instructions", "agent.instructions", "writer", ""),
  ])
  func test_whatCannotBeLookedAtBecauseOfAFault_isAProblem_neverOk(
    what: String, id: String, subject: String, dependent: String
  ) throws {
    var well = try Well()
    let fixture = well.hooked.world.fixture
    switch what {
    case "token": well.token = nil
    case "status": well.programs.status = "nonsense"
    case "version": well.programs.version = ""
    case "log":
      let log = well.home.appendingPathComponent(
        ".local/state/agent-mail/hook-commline/writer/events.jsonl")
      try FileManager.default.createDirectory(at: log, withIntermediateDirectories: true)
    default:
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o000], ofItemAtPath: well.instruction("writer").path)
      _ = fixture
    }

    let report = try well.run()

    #expect(well.state(report, id, subject) == .problem, "\(what): \(report.checks)")
    #expect(report.problems >= 1, "so it does not end with 0")
    if !dependent.isEmpty {
      #expect(
        well.state(report, dependent) == .notChecked, "what depends on the fault is not ok")
    }
  }

  @Test func test_theLastLine_countsProblemsAndWhatWasNotChecked() throws {
    var well = try Well()
    well.token = nil

    let report = try well.run()

    let last = try #require(report.lines { $0 }.last)
    let skipped = report.checks.filter { $0.state == .notChecked }.count
    #expect(
      last == "1 problem, \(skipped) things not checked. Nothing was changed.", "\(last)")
  }

  @Test func test_aDamagedRecordAlone_isAProblem_notNothingSetUp() throws {
    let fixture = try SetupFixture()
    let record = fixture.layout.supportFolder.appendingPathComponent(
      "setup/\(String(repeating: "a", count: 64)).jsonl")
    try fixture.write("not a record\n", to: record)

    let report = try Doctor(
      home: fixture.home, connect: { _ in CommlineStore() }, ownerToken: { "t" },
      programs: Programs()
    ).run()

    #expect(report.problems == 1, "\(report.checks)")
    #expect(report.notes.isEmpty, "something was set up and cannot be read: \(report.notes)")
  }

  @Test func test_aRecordWithACutLine_isReadAndLeftAsItIs() throws {
    let well = try Well()
    let folder = well.hooked.world.fixture.layout.supportFolder.appendingPathComponent("setup")
    let name = try #require(
      try FileManager.default.contentsOfDirectory(atPath: folder.path).first {
        $0.hasSuffix(".jsonl") && $0.count == 70
      })
    let record = folder.appendingPathComponent(name)
    var bytes = try Data(contentsOf: record)
    bytes.append(Data(#"{"v":1,"eve"#.utf8))
    try bytes.write(to: record)
    let held = try ApplyJournal.open(
      planSHA256: String(repeating: "b", count: 64), home: well.home)

    let report = try well.run()
    withExtendedLifetime(held) {}

    #expect(try Data(contentsOf: record) == bytes, "not a byte of the record changed")
    #expect(well.state(report, "agent.principal") == .ok, "\(report.checks)")
  }

  @Test func test_anAgentThatNothingTellsToLook_isNotSaidToBeReached() throws {
    let world = try CommlineWorld()
    _ = try world.apply()
    let store = world.store

    let report = try Doctor(
      home: world.fixture.home, connect: { _ in store }, ownerToken: { "owner-credential" },
      programs: Programs()
    ).run()

    #expect(
      report.checks.contains { $0.id == "agent.delivery" && $0.state == .notChecked },
      "\(report.checks)")
  }

  private func words(of line: String) throws -> [String] {
    let file = FileManager.default.temporaryDirectory
      .appendingPathComponent("words-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let script = "for word in \(line); do printf '%s\\n' \"$word\"; done > '\(file.path)'"
    try #require(
      QuietPrograms().status(of: "/bin/sh", ["-c", script]) == 0, "the shell reads it: \(line)")
    return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
  }

  @Test(arguments: ["section", "tokenMode", "hookEntry", "grant", "drift", "disabled", "tokenGone"])
  func test_everyFixLine_isReadByAShellAsItWasMeant(what: String) throws {
    let well = try Well(homeName: "home of o'neil")
    try breakIt(what, well)

    let report = try well.run()

    let fixes = report.checks.filter { $0.state == .problem && !$0.fix.isEmpty }
    for check in fixes {
      for word in try check.fix.flatMap({ try words(of: $0) })
      where word.hasPrefix(well.home.deletingLastPathComponent().path) {
        // A file a command is about to make is not there yet; its folder is.
        let folder = (word as NSString).deletingLastPathComponent
        #expect(
          FileManager.default.fileExists(atPath: word)
            || FileManager.default.fileExists(atPath: folder),
          "a whole path: \(word) in \(check.fix)")
      }
    }
    #expect(report.problems >= 1, "something is named")
  }

  @Test func test_theFixForAWrongTokenMode_mendsIt() throws {
    let well = try Well(homeName: "home of o'neil")
    try breakIt("tokenMode", well)
    let check = try #require(
      try well.run().checks.first { $0.id == "agent.token" && $0.state == .problem })
    let fix = try #require(check.fix.first, "a command")

    #expect(QuietPrograms().status(of: "/bin/sh", ["-c", fix]) == 0, "it runs: \(fix)")

    #expect(well.state(try well.run(), "agent.token") == .ok, "\(fix)")
  }

  /// Where a hook keeps what it has told is no part of which mail it reaches.
  @Test func test_aBindingThatDiffersOnlyInItsStateFolder_isOk() throws {
    let well = try Well()
    let bindings = well.hooked.hook.bindings
    let text = try String(contentsOf: bindings, encoding: .utf8)
    let changed = text.replacing(
      try Regex("\"state_dir\":\"[^\"]*\""), with: "\"state_dir\":\"/own\"")
    try #require(changed != text, "the line has a state_dir")
    try well.hooked.world.fixture.write(changed, to: bindings)

    #expect(well.state(try well.run(), "agent.hook") == .ok, "set up by hand is set up")
  }

  @Test(arguments: ["section", "hookEntry", "binding"])
  func test_theFixLink_mendsWhatLinkMade(what: String) throws {
    let well = try Well()
    try breakIt(what, well)
    let failing = try well.run().checks.first { $0.state == .problem }
    #expect(
      failing?.fix.first?.contains("setup link --plan") == true, "\(String(describing: failing))")

    _ = try well.hooked.link()

    let left = try well.run().checks.filter { $0.state == .problem }
    #expect(left.isEmpty, "\(what): \(left)")
  }

  @Test func test_anAgentMissingFromTheSettings_getsTheAddCommandWithItsWords() throws {
    let well = try Well()
    try well.hooked.world.fixture.write(
      #"{"version":1,"families":{},"agents":{}}"#,
      to: well.home.appendingPathComponent(".config/agent-mail/agents_settings.json"))
    well.programs.status = #"{"agents":[{"name":"reader"}],"degraded":[],"findings":[]}"#

    let check = try #require(
      try well.run().checks.first { $0.id == "agent.mail_settings" && $0.subject == "writer" })
    let fix = try #require(check.fix.first, "a command")

    let words = try words(of: fix)
    #expect(words.first?.hasSuffix("/bin/mail-settings") == true, "by its full path: \(fix)")
    #expect(Array(words.dropFirst().prefix(2)) == ["add-agent", "writer"], "\(fix)")
    #expect(words.contains("p1") && !words.contains { $0.hasPrefix("<") }, "no placeholder: \(fix)")
  }

  @Test(arguments: ["files", "hooksOff", "marker"])
  func test_whatNoCommandMends_isSaidInWords(what: String) throws {
    let well = try Well()
    try breakIt(what, well)

    let report = try well.run()

    let lines = report.lines { $0 }
    #expect(lines.contains { $0.contains("To look at it:") }, "\(what): \(lines)")
  }

  @Test func test_aPartlyUndonePlan_isOneProblem_notAListOfBrokenAgents() throws {
    let well = try Well()
    let sha = try SavedPlan(well.hooked.world.planData).sha256
    let journal = try ApplyJournal.open(planSHA256: sha, home: well.home)
    try journal.undone("agent:step-2")
    _ = consume journal

    let report = try well.run()

    #expect(report.problems == 1, "\(report.checks)")
    #expect(report.checks.first?.text.contains("partly undone") == true, "\(report.checks)")
    #expect(
      report.checks.first?.fix.first?.contains("setup undo --plan") == true, "\(report.checks)")
  }

  @Test func test_anOldErrorOfAnAgentThatIsFineNow_isAFact() throws {
    let well = try Well()
    try breakIt("error", well)

    let report = try well.run()

    let check = report.checks.first { $0.id == "agent.recent_error" && $0.subject == "writer" }
    #expect(check?.state == .ok, "\(String(describing: check))")
    #expect(check?.text.contains("fine since") == true, "with its time")
  }

  @Test func test_anErrorOfADegradedAgent_isAProblem() throws {
    let well = try Well()
    try breakIt("error", well)
    well.programs.status =
      #"{"agents":[{"name":"writer"},{"name":"reader"}],"degraded":[{"agent":"writer","reason":"x"}]}"#

    #expect(well.state(try well.run(), "agent.recent_error") == .problem, "it is failing now")
  }

  @Test func test_aTestMessageLeftPending_isNamed() throws {
    let well = try Well()
    well.programs.refusesRead = true

    let checks = try Doctor(
      home: well.home, connect: { _ in well.store }, ownerToken: { "owner-credential" },
      programs: well.programs
    ).roundTrip(prompt: ApplyFakePrompt(), clean: { $0 })

    #expect(checks.contains { $0.text.contains("message-7") }, "\(checks)")
  }

  @Test func test_aRoundTripThroughMailboxFiles_usesAPeerAndTheAgent() throws {
    let world = try CommlineWorld(onFile: true)
    _ = try world.apply()
    let programs = Programs()

    let checks = try Doctor(
      home: world.fixture.home, connect: { _ in world.store }, ownerToken: { "t" },
      programs: programs
    ).roundTrip(prompt: ApplyFakePrompt(), clean: { $0 })

    #expect(checks.map(\.state) == [.ok, .ok], "\(checks)")
    #expect(programs.calls.filter { $0.hasPrefix("agent-mail") }.count == 8, "\(programs.calls)")
  }

  @Test func test_anotherVersionOfCommline_isNamed() throws {
    let well = try Well()
    well.programs.commline = "0.3.0"

    #expect(well.state(try well.run(), "programs", "Programs") == .problem, "they differ")
  }

  @Test func test_aMovedConfigFolder_isNamed() throws {
    let well = try Well()

    let report = try Doctor(
      home: well.home, connect: { _ in well.store }, ownerToken: { "owner-credential" },
      programs: well.programs, moved: [.claudeCode]
    ).run()

    #expect(well.state(report, "agent.hook") == .problem, "\(report.checks)")
  }

  @Test func test_managedSettings_areNamedForAHookedAgent() throws {
    struct Managed: FileProbe {
      private let disk = DiskFileProbe()
      func kind(of path: String) -> FileKind {
        path.hasSuffix("/managed-settings.json") ? .file : disk.kind(of: path)
      }
      func contents(of path: String, limit: Int) throws -> Data {
        try disk.contents(of: path, limit: limit)
      }
      func entries(of path: String) throws -> [String] { try disk.entries(of: path) }
    }
    let well = try Well()

    let report = try Doctor(
      home: well.home, connect: { _ in well.store }, ownerToken: { "owner-credential" },
      programs: well.programs, files: Managed()
    ).run()

    #expect(well.state(report, "agent.hook") == .problem, "\(report.checks)")
  }

  @Test func test_aBadTokenOfAnotherHome_isNotMendedByTouchingThisOne() throws {
    var well = try Well()
    well.token = nil
    let owner = well.hooked.world.fixture.layout.ownerTokenURL

    let kept = try #require(try well.run().checks.first { $0.id == "service" })
    #expect(kept.fix.isEmpty, "the home has a token; only the file given was bad: \(kept.fix)")
    try FileManager.default.removeItem(at: owner)
    let lost = try #require(try well.run().checks.first { $0.id == "service" })

    #expect(
      lost.fix.first?.contains("--home") == true,
      "it names the home that was looked at: \(lost.fix)")
  }

  @Test func test_aRunThatNeverFinished_andWasReplaced_isNotNamed() throws {
    let well = try Well()
    let folder = well.hooked.world.fixture.layout.supportFolder.appendingPathComponent("setup")
    let name = try #require(
      try FileManager.default.contentsOfDirectory(atPath: folder.path).first {
        $0.hasSuffix(".jsonl") && $0.count == 70
      })
    let lines = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    // An earlier attempt of the same agents that stopped: the same plan, without its end.
    let old = String(repeating: "0", count: 64)
    let cut = lines.split(separator: "\n").dropLast().joined(separator: "\n") + "\n"
    let sha = String(name.dropLast(6))
    let record = folder.appendingPathComponent(old + ".jsonl")
    try Data(cut.replacingOccurrences(of: sha, with: old).utf8).write(to: record)
    let plan = try Data(contentsOf: folder.appendingPathComponent(sha + ".plan.json"))
    try Data(String(decoding: plan, as: UTF8.self).replacingOccurrences(of: sha, with: old).utf8)
      .write(to: folder.appendingPathComponent(old + ".plan.json"))
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: record.path)

    let report = try well.run()

    #expect(!report.checks.contains { $0.id == "records" }, "\(report.checks)")
  }

  @Test func test_anAgentGoneFromTheSettings_getsTheAddCommand_alsoWhenMailStatusFails() throws {
    let well = try Well()
    try well.hooked.world.fixture.write(
      #"{"version":1,"families":{},"agents":{}}"#,
      to: well.home.appendingPathComponent(".config/agent-mail/agents_settings.json"))
    well.programs.status = "no family named demo"

    let check = try #require(
      try well.run().checks.first { $0.id == "agent.mail_settings" && $0.subject == "writer" })

    #expect(check.fix.first?.contains("add-agent") == true, "\(check)")
  }

  @Test func test_aHookAnotherRunAdded_isStillSeenAsThere() throws {
    let well = try Well()
    let folder = well.hooked.world.fixture.layout.supportFolder.appendingPathComponent("setup")
    for name in try FileManager.default.contentsOfDirectory(atPath: folder.path)
    where name.hasSuffix(".hook.jsonl") {
      try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }

    #expect(
      well.state(try well.run(), "agent.hook") == .ok, "the entries and the binding are there")
  }

  private func advice(_ what: String, _ id: String) throws -> DoctorCheck {
    let well = try Well()
    try breakIt(what, well)
    return try #require(
      try well.run().checks.first {
        $0.id == id && $0.subject == "writer" && $0.state == .problem
      }, "\(what) is named")
  }

  @Test func test_aDisabledPrincipal_isEnabledAndGivenANewToken() throws {
    let check = try advice("disabled", "agent.principal")

    #expect(check.fix.count == 3, "enable, move the dead token aside, issue: \(check.fix)")
    #expect(check.fix.first?.contains(" principal enable p1 ") == true, "\(check.fix)")
    #expect(check.fix.dropFirst().first?.hasPrefix("/bin/mv ") == true, "\(check.fix)")
    #expect(check.fix.last?.contains(" credential issue p1 --token-out ") == true, "\(check.fix)")
  }

  @Test func test_aTokenFileThatIsGone_isIssuedAgain() throws {
    let check = try advice("tokenGone", "agent.token")

    #expect(check.fix.count == 1, "nothing to move aside: \(check.fix)")
    #expect(check.fix.first?.contains(" credential issue p1 --token-out ") == true, "\(check.fix)")
    #expect(
      check.text.contains("stays valid"), "an earlier token that is live stays: \(check.text)")
  }

  @Test func test_anotherAgentsToken_isMovedAsideAndIssuedAgain() throws {
    let check = try advice("otherToken", "agent.token")

    #expect(check.fix.count == 2, "\(check.fix)")
    #expect(
      check.fix.first?.hasPrefix("/bin/mv ") == true, "issue does not overwrite: \(check.fix)")
    #expect(check.fix.last?.contains(" credential issue p1 ") == true, "\(check.fix)")
  }

  private func breakIt(_ what: String, _ well: Well) throws {
    let fixture = well.hooked.world.fixture
    switch what {
    case "section": try fixture.write("notes only\n", to: well.instruction("writer"))
    case "tokenMode":
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o644],
        ofItemAtPath: fixture.layout.storeFolder.appendingPathComponent("agents/p1.token").path)
    case "hookEntry": try fixture.write("{}", to: well.hooked.settings)
    case "binding": try fixture.write(#"{"version":1,"agents":[]}"#, to: well.hooked.hook.bindings)
    case "grant": well.store.grants = []
    case "drift": try well.writeSettings(principal: "p9")
    case "tokenGone":
      try FileManager.default.removeItem(
        at: fixture.layout.storeFolder.appendingPathComponent("agents/p1.token"))
    case "otherToken":
      try fixture.write(
        "agent-credential-p2\n",
        to: fixture.layout.storeFolder.appendingPathComponent("agents/p1.token"))
    case "disabled": well.store.principals[0].enabled = false
    case "files":
      try fixture.write(
        "other words\n", to: fixture.layout.storeFolder.appendingPathComponent("agents/p1.md"))
    case "hooksOff": try fixture.write(#"{"disableAllHooks":true}"#, to: well.hooked.settings)
    case "marker":
      try fixture.write(
        "<!-- commline-mail:begin -->\n", to: well.home.appendingPathComponent(".claude/CLAUDE.md"))
    default:
      let at = Int(Date().timeIntervalSince1970 * 1000)
      try fixture.write(
        #"{"at_ms":\#(at),"kind":"wake_channel_failure","detail":"refused"}"# + "\n",
        to: well.home.appendingPathComponent(
          ".local/state/agent-mail/hook-commline/writer/events.jsonl"))
    }
  }

  @Test func test_withoutAnyRecord_itSaysThatNothingWasSetUp() throws {
    let fixture = try SetupFixture()

    let report = try Doctor(
      home: fixture.home, connect: { _ in CommlineStore() }, ownerToken: { "t" },
      programs: Programs()
    ).run()

    #expect(report.problems == 0, "nothing to mend")
    #expect(report.notes.first?.contains("Nothing was set up") == true, "\(report.notes)")
  }

  @Test func test_itChangesNothing_andAsksOnlyToRead() throws {
    let well = try Well()
    let before = try FileManager.default.subpathsOfDirectory(atPath: well.home.path).sorted()

    _ = try well.run()

    let after = try FileManager.default.subpathsOfDirectory(atPath: well.home.path).sorted()
    #expect(after == before, "no file appears or goes")
    #expect(
      well.programs.calls.allSatisfy {
        $0.hasSuffix("--version") || $0.hasPrefix("mail-status")
      }, "\(well.programs.calls)")
  }
}

extension DoctorTests {
  /// The home of these tests is not the person's own, so a command without it would act there.
  @Test func test_everyInstallTheDoctorNamesIsOneOfTheHomeLookedAt() throws {
    let well = try Well()
    try FileManager.default.removeItem(
      at: MailLayout(home: well.home).binFolder.appendingPathComponent("mail-status"))

    let report = try well.run()

    let look = try #require(report.checks.first { $0.id == "programs" }).look
    #expect(look.contains("`commline install --home \(well.home.path)`"), "\(look)")
  }
}

extension DoctorTests {
  @Test func test_aServiceOfAnotherHomeThatDoesNotAnswer_isStartedForThatHome() throws {
    let well = try Well()
    struct Silent: ServiceConnection {
      func exchange(_ request: WireRequest) throws -> WireResponse {
        throw ServiceConnectionError.unreachable("not ready")
      }
    }

    let report = try Doctor(
      home: well.home, connect: { _ in Silent() }, ownerToken: { "t" }, programs: well.programs
    ).run()

    let look = try #require(report.checks.first { $0.id == "service" }).look
    #expect(look.contains("`commline install --home \(well.home.path)`"), "\(look)")
  }
}
