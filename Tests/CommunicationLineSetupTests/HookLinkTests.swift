import CommunicationLineInstall
import CommunicationLineSetup
import Foundation
import Testing

private struct Untracked: TrackingProbe {
  func state(of path: String) -> TrackingState { .free }
}

/// Stands for `mail-hook bind` and `unbind`: keeps `wake.json` as the program would.
final class FakeHook: HookRunner {
  let home: URL
  private(set) var calls: [[String]] = []
  var bindStatus: Int32 = 0
  /// This many binds are made and then reported as failed, as a run cut right after them.
  var failsAfterBinding = 0

  init(_ home: URL) { self.home = home }

  var bindings: URL { home.appendingPathComponent(".config/agent-mail/wake.json") }

  var entries: [[String: Any]] {
    guard let data = FileManager.default.contents(atPath: bindings.path),
      let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { return [] }
    return document["agents"] as? [[String: Any]] ?? []
  }

  /// The path as the system resolves it, which is how `mail-hook` keeps a folder.
  private func resolved(_ path: String) -> String {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard realpath(path, &buffer) != nil else { return path }
    return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
  }

  func mailHook(_ arguments: [String]) throws -> Int32 {
    calls.append(arguments)
    func value(_ name: String) -> String {
      let found = arguments.firstIndex(of: name).map { arguments[$0 + 1] } ?? ""
      return name == "--folder" ? resolved(found) : found
    }
    // The fields of the line, as `mail-hook` writes them from its options.
    func reached(_ name: String) -> [String: String] {
      var fields = ["name": name]
      for (option, key) in [
        ("--store", "store"), ("--token-file", "token_file"), ("--commline", "binary"),
        ("--state-dir", "state_dir"), ("--settings-dir", "settings_dir"),
        ("--agent-entry", "agent_entry"),
      ] where arguments.contains(option) {
        fields[key] = value(option)
      }
      return fields
    }
    var agents = entries
    let kind = arguments.contains("--as") ? "facade" : "commline"
    let name = value(arguments.contains("--as") ? "--as" : "--name")
    let same = { (entry: [String: Any]) in
      entry["client"] as? String == value("--client")
        && entry["folder"] as? String == value("--folder")
        && (entry[kind] as? [String: String])?["name"] == name
    }
    if arguments.first == "bind" {
      guard bindStatus == 0 else { return bindStatus }
      if arguments.contains("--agent-entry") { agents.removeAll(where: same) }
      if !agents.contains(where: same) {
        agents.append([
          "client": value("--client"), "folder": value("--folder"), kind: reached(name),
        ])
      }
    } else {
      guard agents.contains(where: same) else { return 1 }
      agents.removeAll(where: same)
    }
    try FileManager.default.createDirectory(
      at: bindings.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["version": 1, "agents": agents])
      .write(to: bindings)
    if arguments.first == "bind", failsAfterBinding > 0 {
      failsAfterBinding -= 1
      return 1
    }
    return 0
  }
}

/// A home where a plan that asks for the hook was applied.
struct Hooked {
  let world: CommlineWorld
  let hook: FakeHook
  let prompt = ApplyFakePrompt()
  let settings: URL
  static let before = "{\n  \"model\": \"x\"\n}\n"

  init(
    settingsHad: String? = Hooked.before, client: String = "claude-code", onFile: Bool = false,
    linked: Bool = false, homeName: String = "fixture-home"
  ) throws {
    world = try CommlineWorld(
      linked: linked, onFile: onFile, hooks: true, client: client, homeName: homeName)
    hook = FakeHook(world.fixture.home)
    let home = world.fixture.home
    settings = home.appendingPathComponent(".claude/settings.json")
    if let settingsHad { try world.fixture.write(settingsHad, to: settings) }
    _ = try world.apply()
    // The doctor compares the instructions apply wrote, so they stay for it.
    for id in ["p1", "p2"] where !linked {
      try world.fixture.write(
        "instructions\n",
        to: world.fixture.layout.storeFolder.appendingPathComponent("agents/\(id).md"))
    }
    try world.fixture.write(
      "", to: MailLayout(home: home).binFolder.appendingPathComponent("mail-hook"), mode: 0o700)
  }

  func link(
    print: Bool = false, otherHome: Bool = false, moved: Set<ClientID> = [], hooks: Bool = true
  ) throws -> SetupLink.Outcome {
    let home = world.fixture.home
    return try SetupLink(
      home: home, otherHome: otherHome, prompt: prompt,
      target: LinkTarget(home: home, tracking: Untracked()),
      hooks: hooks ? hook : nil, moved: moved, clean: { $0 }
    ).run(world.planData, path: "/tmp/plan.json", print: print)
  }

  var settingsText: String? { try? String(contentsOf: settings, encoding: .utf8) }

  var hookEvents: [String] {
    guard let data = FileManager.default.contents(atPath: settings.path),
      let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let hooks = document["hooks"] as? [String: [Any]]
    else { return [] }
    return hooks.keys.sorted()
  }
}

struct HookLinkTests {
  @Test func test_aClientFolderSwappedForALinkWhileTheQuestionStands_isRefused() throws {
    let hooked = try Hooked()
    let folder = hooked.settings.deletingLastPathComponent()
    let elsewhere = hooked.world.fixture.home.appendingPathComponent("elsewhere")
    try hooked.world.fixture.write(
      Hooked.before, to: elsewhere.appendingPathComponent("settings.json"))
    hooked.prompt.whileAsked = {
      try? FileManager.default.removeItem(at: folder)
      try? FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)
    }

    let refused = #expect(throws: ApplyRefused.self) { try hooked.link() }

    #expect(refused?.code == "target_linked", "\(String(describing: refused))")
    #expect(
      try String(contentsOf: elsewhere.appendingPathComponent("settings.json"), encoding: .utf8)
        == Hooked.before, "nothing is written where the link leads")
    #expect(hooked.hook.entries.isEmpty, "and no folder is bound")
  }

  @Test func test_aParentOfAnAgentFolderSwappedForALinkWhileTheQuestionStands_isRefused() throws {
    let hooked = try Hooked()
    let home = hooked.world.fixture.home
    let folder = home.appendingPathComponent("hooked")
    let elsewhere = home.appendingPathComponent("never-shown")
    for name in ["writer", "reader"] {
      try FileManager.default.createDirectory(
        at: elsewhere.appendingPathComponent(name), withIntermediateDirectories: true)
    }
    hooked.prompt.whileAsked = {
      try? FileManager.default.removeItem(at: folder)
      try? FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)
    }

    let refused = #expect(throws: ApplyRefused.self) { try hooked.link() }

    #expect(refused?.code == "target_changed", "\(String(describing: refused))")
    #expect(hooked.hook.entries.isEmpty, "and no folder is bound")
  }

  @Test func test_link_bindsEachAgent_thenAddsOneHookToTheClientFile() throws {
    let hooked = try Hooked()

    let outcome = try hooked.link()

    #expect(hooked.hook.entries.count == 2, "both agents are bound")
    #expect(
      hooked.hookEvents
        == ["Interrupt", "SessionEnd", "SessionStart", "Stop", "StopFailure", "UserPromptSubmit"],
      "one entry per event")
    #expect(hooked.settingsText?.hasPrefix("{\n  \"model\": \"x\"") == true, "the rest stays")
    guard case .linked(let files) = outcome else {
      Issue.record("linked: \(outcome)")
      return
    }
    #expect(files.contains(hooked.settings.path), "the client file is named")
  }

  @Test func test_theScreen_showsTheBindingsTheEntriesAndTheWarning() throws {
    let hooked = try Hooked()
    hooked.prompt.answer = "n"

    #expect(throws: ApplyRefused.self) { try hooked.link() }

    let screen = try #require(hooked.prompt.asked.first)
    #expect(screen.contains("A hook is a program your client runs by itself."), "\(screen)")
    #expect(screen.contains("already open"), "an open session keeps the old hook: \(screen)")
    #expect(screen.contains("mail-hook"), "the entry itself: \(screen)")
    #expect(screen.contains("writer"), "who is bound: \(screen)")
    #expect(hooked.settingsText == Hooked.before, "nothing was written")
    #expect(hooked.hook.calls.isEmpty, "and nothing bound")
  }

  @Test func test_aSecondRun_findsItDone() throws {
    let hooked = try Hooked()
    _ = try hooked.link()
    let text = hooked.settingsText

    #expect(try hooked.link() == .alreadyLinked, "nothing to do")
    #expect(hooked.settingsText == text, "nothing changed")
    #expect(hooked.prompt.asked.count == 1, "nobody is asked again")
  }

  @Test func test_aBindingThatIsRefused_leavesTheClientFileAlone() throws {
    let hooked = try Hooked()
    hooked.hook.bindStatus = 1

    #expect(throws: ApplyIncomplete.self) { try hooked.link() }

    #expect(hooked.settingsText == Hooked.before, "no hook without its binding")
  }

  @Test func test_aClientFileThatChangesDuringTheQuestion_isNotWritten() throws {
    let hooked = try Hooked()
    hooked.prompt.whileAsked = {
      try? hooked.world.fixture.write("{\"model\":\"y\"}", to: hooked.settings)
    }

    let refused = #expect(throws: ApplyRefused.self) { try hooked.link() }

    #expect(refused?.code == "target_changed", "what was shown is not what is there")
    #expect(hooked.settingsText == "{\"model\":\"y\"}", "left as the person has it")
    #expect(hooked.hook.calls.isEmpty, "nothing bound either")
  }

  @Test func test_aHookOfAnotherClient_isPrintedToo_andHasNoFile() throws {
    let hooked = try Hooked(client: "gemini-cli")

    let outcome = try hooked.link(print: true)

    guard case .printed(let lines) = outcome else {
      Issue.record("print is the way out it names: \(outcome)")
      return
    }
    #expect(lines.contains { $0.contains("writer") }, "it says which agent has none")
  }

  @Test func test_theRefusalOfAnotherClient_ofAnotherHome_namesThatHome() throws {
    let hooked = try Hooked(client: "gemini-cli")

    let refused = #expect(throws: ApplyRefused.self) { try hooked.link(otherHome: true) }

    let command = "commline setup link --print --home \(hooked.world.fixture.home.path)"
    #expect(refused?.reason.contains(command) == true, "\(String(describing: refused))")
  }

  @Test func test_theScreenOfHooksAlone_doesNotSpeakOfMailSections() throws {
    let hooked = try Hooked()
    hooked.prompt.answer = "n"

    #expect(throws: ApplyRefused.self) { try hooked.link() }

    let screen = try #require(hooked.prompt.asked.first)
    #expect(!screen.contains("mail section"), "there is none: \(screen)")
  }

  @Test func test_anAgentOnAMailboxFile_isBoundByItsNameAndItsFolders() throws {
    let hooked = try Hooked(onFile: true)

    _ = try hooked.link()

    let words = try #require(hooked.hook.calls.first, "a bind")
    #expect(words.starts(with: ["bind", "--config"]), "\(words)")
    let after = { (name: String) in words.firstIndex(of: name).map { words[$0 + 1] } }
    #expect(after("--as") == "writer", "\(words)")
    let home = hooked.world.fixture.home.path
    #expect(after("--settings-dir") == home + "/.config/agent-mail", "\(words)")
    #expect(after("--state-dir") == home + "/.local/state/agent-mail/writer", "\(words)")
  }

  @Test func test_aCommlineBinding_keepsItsStateInTheHomeThatIsSetUp() throws {
    let hooked = try Hooked()

    _ = try hooked.link()

    let words = try #require(hooked.hook.calls.first, "a bind")
    let state = words.firstIndex(of: "--state-dir").map { words[$0 + 1] }
    #expect(
      state == hooked.world.fixture.home.path + "/.local/state/agent-mail/hook-commline/writer",
      "mail-hook would take the account's home: \(words)")
  }

  @Test func test_print_writesNothing() throws {
    let hooked = try Hooked()

    let outcome = try hooked.link(print: true)

    guard case .printed(let lines) = outcome else {
      Issue.record("it prints: \(outcome)")
      return
    }
    #expect(lines.contains { $0.contains("mail-hook") }, "the entries")
    #expect(hooked.settingsText == Hooked.before, "nothing written")
    #expect(hooked.hook.calls.isEmpty, "nothing bound")
  }
}
