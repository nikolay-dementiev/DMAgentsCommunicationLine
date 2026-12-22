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

    #expect(kept(outcome).contains { $0.contains("may still run") }, "\(outcome)")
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
}
