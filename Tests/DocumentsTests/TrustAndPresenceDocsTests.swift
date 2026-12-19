import AgentMailHook
import Foundation
import Testing

/// The statements of the trust page and the presence page that a reader acts on.
struct TrustAndPresenceDocsTests {
  @Test func test_theTrustPage_namesWhatTheLockScreenShowsForBothDetailSettings() throws {
    let page = try Repository.text("docs/trust-model.md")

    #expect(page.contains("A locked screen may show agent names."), "names are on the lock screen")
    #expect(page.contains("`detail minimal`"), "the setting that hides them is named")
    #expect(page.contains("`detail names` (the default)"), "the default is said to show names")
  }

  @Test func test_theTrustPage_saysOneAgentCanActAsAnother() throws {
    let page = try Repository.text("docs/trust-model.md")

    #expect(
      page.contains(
        "read the token file of any other agent and the\n  owner token, and act in their name"),
      "the basic mode has no separation between agents")
    #expect(page.contains("Another account"), "other accounts are the ones kept out")
  }

  @Test func test_theDetailSettingsOfThePage_areTheOnesTheProgramTakes() throws {
    let wake = try Repository.text("docs/agent-mail/wake.md")

    #expect(wake.contains("mail-wake detail names|minimal"), "the synopsis lists both values")
  }

  @Test func test_thePresencePage_namesEveryClientOfTheHookPage() throws {
    let page = try Repository.text("docs/presence-hooks-notifications.md")
    let hooks = try Repository.text("docs/agent-mail/hooks.md")

    for client in ["Claude Code", "Codex", "Qwen Code", "Copilot CLI"] {
      #expect(page.contains("| \(client) |"), "\(client) has a row on the presence page")
      #expect(hooks.contains("| \(client) |"), "\(client) has a row on the hook page")
    }
  }

  @Test func test_thePresencePage_saysTheTwoNewerClientsGetNoPresence() throws {
    let page = try Repository.text("docs/presence-hooks-notifications.md")
    let hooks = try Repository.text("docs/agent-mail/hooks.md")

    #expect(
      hooks.contains(
        "So Qwen Code and Copilot CLI get the mail check at the end of a turn, and **no presence**"),
      "the hook page says it")
    #expect(page.contains("| Qwen Code | yes | no:"), "the presence page agrees for Qwen Code")
    #expect(page.contains("| Copilot CLI | yes | no:"), "the presence page agrees for Copilot CLI")
  }

  @Test func test_theClientNamesOfThePage_areTheOnesBindTakes() throws {
    let page = try Repository.text("docs/presence-hooks-notifications.md")
    let arguments = [
      "bind", "--config", "/c/wake.json", "--client", "claude-code", "--folder", "/p", "--as", "a",
    ]

    #expect(throws: Never.self, "the client of the example is taken") {
      _ = try HookArguments.parse(arguments)
    }
    #expect(page.contains("--client claude-code"), "the page uses that client name")
  }
}
