import CommunicationLineInstall
import CommunicationLineSetup
import Foundation
import Testing

private func undo(
  _ hooked: Hooked, prompt: ApplyFakePrompt = ApplyFakePrompt(), dryRun: Bool = false
)
  throws -> SetupUndo.Outcome
{
  let remover = Remover(hooked.world.fixture)
  remover.hook = hooked.hook
  let store = hooked.world.store
  return try SetupUndo(
    home: hooked.world.fixture.home, prompt: prompt, runner: remover, connect: { _ in store },
    ownerToken: { "owner-credential" }, clean: { $0 }
  ).run(hooked.world.planData, dryRun: dryRun)
}

private func kept(_ outcome: SetupUndo.Outcome) -> [String] {
  if case .undone(let kept) = outcome { kept } else { [] }
}

struct HookUndoTests {
  @Test func test_undo_unbinds_thenPutsTheClientFileBackByteForByte() throws {
    let hooked = try Hooked()
    _ = try hooked.link()

    let outcome = try undo(hooked)

    #expect(kept(outcome).isEmpty, "\(outcome)")
    #expect(hooked.hook.entries.isEmpty, "no binding left")
    #expect(hooked.settingsText == Hooked.before, "the bytes it had")
  }

  @Test func test_theScreen_namesTheHookTheBindingsAndOpenSessions() throws {
    let hooked = try Hooked()
    _ = try hooked.link()
    let prompt = ApplyFakePrompt()
    prompt.answer = "n"

    #expect(throws: ApplyRefused.self) { try undo(hooked, prompt: prompt) }

    let screen = try #require(prompt.asked.first)
    #expect(screen.contains("Remove the hook from ~/.claude/settings.json"), "\(screen)")
    #expect(screen.contains("wake.json"), "\(screen)")
    #expect(screen.contains("already open"), "\(screen)")
    #expect(hooked.hook.entries.count == 2, "nothing was taken back")
  }

  @Test func test_aFileThatLinkMade_isDeleted() throws {
    let hooked = try Hooked(settingsHad: nil)
    _ = try hooked.link()

    _ = try undo(hooked)

    #expect(hooked.settingsText == nil, "it was not there before")
  }

  @Test func test_anEditedClientFile_losesOnlyTheHook() throws {
    let hooked = try Hooked()
    _ = try hooked.link()
    let edited = (hooked.settingsText ?? "").replacingOccurrences(of: "\"x\"", with: "\"y\"")
    try hooked.world.fixture.write(edited, to: hooked.settings)

    let outcome = try undo(hooked)

    #expect(kept(outcome).isEmpty, "\(outcome)")
    #expect(hooked.hookEvents.isEmpty, "our entries are gone")
    #expect(hooked.settingsText?.contains("\"y\"") == true, "the edit stays")
  }

  @Test func test_anEntryThePersonChanged_isKept_andSaidToRun() throws {
    let hooked = try Hooked()
    _ = try hooked.link()
    let edited = (hooked.settingsText ?? "").replacingOccurrences(
      of: #""timeout":10"#, with: #""timeout":11"#)
    try hooked.world.fixture.write(edited, to: hooked.settings)

    let outcome = try undo(hooked)

    #expect(kept(outcome).contains { $0.contains("still runs mail-hook") }, "\(outcome)")
  }

  @Test func test_anotherBindingOfTheClient_keepsTheHook() throws {
    let hooked = try Hooked()
    _ = try hooked.link()
    _ = try hooked.hook.mailHook([
      "bind", "--client", "claude-code", "--folder", "/elsewhere", "--name", "stranger",
    ])

    let outcome = try undo(hooked)

    #expect(hooked.hook.entries.count == 1, "theirs stays")
    #expect(!hooked.hookEvents.isEmpty, "and the hook it needs")
    #expect(kept(outcome).contains { $0.contains("another binding") }, "\(outcome)")
  }

  @Test func test_whatStillUsesThePrograms_isNamedByTheUninstallLine() throws {
    let hooked = try Hooked()
    _ = try hooked.link()
    _ = try hooked.hook.mailHook([
      "bind", "--client", "codex", "--folder", "/elsewhere", "--name", "stranger",
    ])
    let prompt = ApplyFakePrompt()
    prompt.answer = "n"

    #expect(throws: ApplyRefused.self) { try undo(hooked, prompt: prompt) }

    let screen = try #require(prompt.asked.first)
    let line = screen.split(separator: "\n").first { $0.contains("commline uninstall") } ?? ""
    #expect(line.contains("wake.json"), "removing them would break it: \(screen)")
  }

  @Test func test_aFileThePersonAddedTo_isNotDeletedAfterARerun() throws {
    let hooked = try Hooked(settingsHad: nil)
    _ = try hooked.link()
    // The person replaces the file with their own; link puts the hook into it.
    try hooked.world.fixture.write(#"{"model":"mine"}"#, to: hooked.settings)
    _ = try hooked.link()

    _ = try undo(hooked)

    #expect(hooked.settingsText?.contains("mine") == true, "what the person added stays")
  }

  @Test func test_aClientFileEditedAfterACutRun_doesNotStopTheRerun() throws {
    let hooked = try Hooked()
    hooked.hook.bindStatus = 1
    #expect(throws: ApplyIncomplete.self) { try hooked.link() }
    hooked.hook.bindStatus = 0
    _ = try hooked.link()
    let edited = (hooked.settingsText ?? "").replacingOccurrences(of: "\"x\"", with: "\"z\"")
    try hooked.world.fixture.write(edited, to: hooked.settings)

    #expect(try hooked.link() == .alreadyLinked, "an edit beside the hook is no obstacle")
  }

  @Test func test_aClientFileThatIsNoLongerPlainJSON_isKept_andTheRestIsTakenBack() throws {
    let hooked = try Hooked()
    _ = try hooked.link()
    let commented = "// mine\n" + (hooked.settingsText ?? "")
    try hooked.world.fixture.write(commented, to: hooked.settings)

    let outcome = try undo(hooked)

    #expect(kept(outcome).contains { $0.contains("still runs mail-hook") }, "\(outcome)")
    #expect(hooked.hook.entries.isEmpty, "the bindings are taken back")
    #expect(hooked.settingsText == commented, "the file is as the person has it")
  }

  @Test func test_aBindingTheRunDidNotFinish_isNotRemoved() throws {
    let hooked = try Hooked()
    hooked.hook.bindStatus = 1
    #expect(throws: ApplyIncomplete.self) { try hooked.link() }
    hooked.hook.bindStatus = 0
    // The person binds the same agent to the same folder by hand.
    let folder = hooked.world.fixture.home.appendingPathComponent("hooked/writer").path
    _ = try hooked.hook.mailHook([
      "bind", "--client", "claude-code", "--folder", folder, "--name", "writer",
    ])

    let outcome = try undo(hooked)

    #expect(hooked.hook.entries.count == 1, "it may be theirs")
    #expect(kept(outcome).contains { $0.contains("unbind") }, "and it is named: \(outcome)")
  }

  @Test func test_aCopyOfOurEntryWithAnotherTimeout_isNamed_andOursGo() throws {
    let hooked = try Hooked()
    _ = try hooked.link()
    var document = try #require(
      try JSONSerialization.jsonObject(with: Data((hooked.settingsText ?? "").utf8))
        as? [String: Any])
    var hooks = try #require(document["hooks"] as? [String: [Any]])
    let copy = try #require((hooks["Stop"]?.first as? [String: Any]))
    var inner = try #require(copy["hooks"] as? [[String: Any]])
    inner[0]["timeout"] = 99
    hooks["Stop"]?.append(["hooks": inner])
    document["hooks"] = hooks
    try JSONSerialization.data(withJSONObject: document).write(to: hooked.settings)

    let outcome = try undo(hooked)

    #expect(kept(outcome).contains { $0.contains("still runs mail-hook") }, "\(outcome)")
    #expect(hooked.hookEvents == ["Stop"], "ours are cut, the copy stays")
  }

  @Test func test_aBindingWhoseRunStoppedBeforeItsDoneLine_isTheRunsAgain() throws {
    let hooked = try Hooked()
    hooked.hook.failsAfterBinding = 1
    #expect(throws: ApplyIncomplete.self) { try hooked.link() }

    _ = try hooked.link()
    let outcome = try undo(hooked)

    #expect(hooked.hook.entries.isEmpty, "both bindings are taken back: \(outcome)")
    #expect(kept(outcome).isEmpty, "\(outcome)")
  }

  @Test(arguments: ["writable", "linked", "folder"])
  func test_aClientFileThatCannotBeTrustedOrWritten_isRefusedBeforeTheQuestion(how: String) throws {
    let hooked = try Hooked()
    let manager = FileManager.default
    let folder = hooked.settings.deletingLastPathComponent()
    switch how {
    case "writable":
      try manager.setAttributes([.posixPermissions: 0o666], ofItemAtPath: hooked.settings.path)
    case "linked":
      try manager.linkItem(at: hooked.settings, to: folder.appendingPathComponent("second"))
    default:
      try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    }
    defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }

    #expect(throws: ApplyRefused.self, "\(how)") { try hooked.link() }

    #expect(hooked.prompt.asked.isEmpty, "said before the question: \(how)")
    #expect(hooked.hook.calls.isEmpty, "and nothing was bound: \(how)")
  }

  @Test(arguments: ["[]", #"{"hooks":null}"#, #"{"hooks":{"Stop":{}}}"#])
  func test_aClientFileOfAnotherShape_isRefusedWithACode(text: String) throws {
    let hooked = try Hooked()
    try hooked.world.fixture.write(text, to: hooked.settings)

    let refused = #expect(throws: ApplyRefused.self, "\(text)") { try hooked.link() }

    #expect(refused?.code == "hook_file_unreadable", "\(String(describing: refused))")
    #expect(hooked.prompt.asked.isEmpty, "before the question")
  }

  @Test(arguments: [".claude/settings.json", ".claude/settings.local.json"])
  func test_hooksTurnedOffInTheProject_areSaid(file: String) throws {
    let hooked = try Hooked()
    let folder = hooked.world.fixture.home.appendingPathComponent("hooked/writer")
    try hooked.world.fixture.write(
      #"{"disableAllHooks":true}"#, to: folder.appendingPathComponent(file))

    let refused = #expect(throws: ApplyRefused.self) { try hooked.link() }

    #expect(refused?.code == "hooks_off", "\(String(describing: refused))")
  }

  @Test(arguments: [
    "[features]\nhooks = false\n", "features.hooks = false\n", "features = { hooks = false }\n",
    "\"features\".\"hooks\" = false\n", "hooks=false # off\n", "[features]\ncodex_hooks = false\n",
  ])
  func test_hooksTurnedOffForCodex_areSaid(config: String) throws {
    let hooked = try Hooked(client: "codex")
    try hooked.world.fixture.write(
      config, to: hooked.world.fixture.home.appendingPathComponent(".codex/config.toml"))

    let refused = #expect(throws: ApplyRefused.self) { try hooked.link() }

    #expect(refused?.code == "hooks_off", "\(config): \(String(describing: refused))")
  }

  @Test func test_aSymlinkedProjectFileThatTurnsHooksOff_isSaid() throws {
    let hooked = try Hooked()
    let home = hooked.world.fixture.home
    let kept = home.appendingPathComponent("dotfiles/settings.json")
    try hooked.world.fixture.write(#"{"disableAllHooks":true}"#, to: kept)
    let folder = home.appendingPathComponent("hooked/writer/.claude")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: folder.appendingPathComponent("settings.json"), withDestinationURL: kept)

    let refused = #expect(throws: ApplyRefused.self) { try hooked.link() }

    #expect(refused?.code == "hooks_off", "\(String(describing: refused))")
  }

  @Test func test_theRecordHoldsTheEntriesAsTheyWereAdded() throws {
    let hooked = try Hooked()
    _ = try hooked.link()
    let folder = hooked.world.fixture.layout.supportFolder.appendingPathComponent("setup")
    let name = try #require(
      try FileManager.default.contentsOfDirectory(atPath: folder.path).first {
        $0.hasSuffix(".hook.jsonl")
      })
    let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)

    #expect(text.contains("hooked"), "the binding is there")
    let records = text.split(separator: "\n").compactMap { line in
      ((try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any])?["added"]
        .flatMap { ($0 as? String).flatMap { Data(base64Encoded: $0) } }
    }
    #expect(
      records.contains { String(decoding: $0, as: UTF8.self).contains(#""entry":"#) },
      "undo cuts these bytes, not what a later version would write")
  }

  @Test(arguments: [HookClientName.copilot])
  func test_theCopilotFile_isWrittenAndTakenBack(client: HookClientName) throws {
    let hooked = try Hooked(client: client.rawValue)
    let file = hooked.world.fixture.home.appendingPathComponent(".copilot/hooks/agent-mail.json")

    _ = try hooked.link()
    #expect(FileManager.default.fileExists(atPath: file.path), "a file of its own")
    let outcome = try undo(hooked)

    #expect(!FileManager.default.fileExists(atPath: file.path), "and gone again: \(outcome)")
    #expect(hooked.hook.entries.isEmpty, "with the bindings")
  }

  @Test func test_withoutTheHookProgram_undoNamesTheBindingAndGoesOn() throws {
    let hooked = try Hooked()
    _ = try hooked.link()
    try FileManager.default.removeItem(
      at: MailLayout(home: hooked.world.fixture.home).binFolder.appendingPathComponent("mail-hook"))

    let outcome = try undo(hooked)

    #expect(kept(outcome).contains { $0.contains("mail-hook") }, "\(outcome)")
    #expect(hooked.world.enabled == [], "the rest is taken back")
  }
}

enum HookClientName: String, CaseIterable { case copilot = "copilot-cli" }
