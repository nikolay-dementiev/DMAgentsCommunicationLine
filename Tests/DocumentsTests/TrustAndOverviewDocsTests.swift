import Foundation
import Testing

/// The statements of the trust page and the overview page that a reader acts on.
struct TrustAndOverviewDocsTests {
  @Test func test_theTrustPage_namesWhatTheLockScreenShowsForBothDetailSettings() throws {
    let page = try Repository.text("docs/trust-model.md")

    #expect(
      page.contains("A locked screen may\n  show agent names and folders."),
      "names are on the lock screen")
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

  @Test func test_theTrustPage_saysWhatTheOwnerTokenCannotReadAndWhatItCanStillGrant() throws {
    let page = try Repository.text("docs/trust-model.md")

    #expect(
      page.contains("the message operations refuse the owner token"),
      "the owner token does not read message text")
    #expect(
      page.contains("issue a new token for any principal, or a read grant"),
      "the owner token can still reach the mail by issuing a token or a grant")
    #expect(
      !page.contains("Nothing is hidden from it"),
      "the old claim that the owner sees everything is gone")
  }

  @Test func test_theTrustPage_saysTheFileMailboxHasTheRightsThePersonGaveIt() throws {
    let page = try Repository.text("docs/trust-model.md")
    let start = try Repository.text("docs/getting-started.md")

    #expect(
      page.contains("No program checks or sets the rights of a mailbox"),
      "the trust page says nothing guards the mailbox rights")
    #expect(
      start.contains("--create-mailbox") && start.contains("mode 0700"),
      "the page says the folder is made private")
    #expect(
      !page.contains("| Another account of the Mac | Nothing |"),
      "another account is not said to read nothing")
  }

  @Test func test_theTrustPage_saysMailWakeReadsAFileMailboxToCountIt() throws {
    let page = try Repository.text("docs/trust-model.md")
    let start = try Repository.text("docs/getting-started.md")

    #expect(
      page.contains("it opens the mailbox and reads it to count what is not handled"),
      "the trust page says a file mailbox is opened")
    #expect(
      !start.contains("It never reads a message."), "getting started does not claim it never reads")
  }

  @Test func test_theDetailSettingsOfThePage_areTheOnesTheProgramTakes() throws {
    let wake = try Repository.text("docs/agent-mail/wake.md")

    #expect(wake.contains("mail-wake detail names|minimal"), "the synopsis lists both values")
  }

  @Test func test_theOverviewPage_namesEveryClientOfTheHookPage() throws {
    let page = try Repository.text("docs/agent-mail/overview.md")
    let hooks = try Repository.text("docs/agent-mail/hooks.md")

    for client in ["Claude Code", "Codex", "Qwen Code", "Copilot CLI"] {
      #expect(page.contains("| \(client) |"), "\(client) has a row on the overview page")
      #expect(hooks.contains("| \(client) |"), "\(client) has a row on the hook page")
    }
  }

  @Test func test_theOverviewPage_saysTheTwoNewerClientsGetNoPresence() throws {
    let page = try Repository.text("docs/agent-mail/overview.md")
    let hooks = try Repository.text("docs/agent-mail/hooks.md")

    #expect(
      hooks.contains(
        "So Qwen Code and Copilot CLI get the mail check at the end of a turn, and **no presence**"),
      "the hook page says it")
    #expect(page.contains("| Qwen Code | yes | no |"), "the overview page agrees for Qwen Code")
    #expect(page.contains("| Copilot CLI | yes | no |"), "the overview page agrees for Copilot CLI")
  }

  @Test func test_theTrustPage_saysWhatTheStoreFolderAndTheObserverTokenGive() throws {
    let page = try Repository.text("docs/trust-model.md")

    #expect(
      page.contains("Anyone\n  who can read that folder reads them"),
      "who reads the store reads the messages")
    #expect(
      page.contains("names and the number of waiting messages of every\n  family"),
      "the observer token sees every family")
    #expect(page.contains("can forge a notification"), "a notification can be forged")
  }

  @Test func test_installPage_keepsOnlyALinkToTheTrustModel() throws {
    let page = try Repository.text("docs/install.md")

    #expect(page.contains("[The trust model](trust-model.md)"), "the section links the trust page")
    #expect(!page.contains("mode 0600 in folders at mode 0700"), "and does not repeat it")
  }
}
