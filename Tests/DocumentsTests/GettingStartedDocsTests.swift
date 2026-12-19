import AgentMailKit
import Foundation
import Testing

/// The two settings files of the page `getting-started.md`, taken by the parser of the programs.
struct GettingStartedDocsTests {
  private func settings(_ index: Int) throws -> MasterFile {
    let blocks = try Repository.blocks("json", in: "docs/getting-started.md")
    var text = try #require(blocks.dropFirst(index).first, "the page has block \(index)")
    for (name, value) in [
      ("<home>", "/home/reader"), ("<alice-id>", "11111111-1111-4111-8111-111111111111"),
      ("<bob-id>", "22222222-2222-4222-8222-222222222222"),
      ("<alice-token>", "/home/reader/alice.token"), ("<bob-token>", "/home/reader/bob.token"),
    ] {
      text = text.replacingOccurrences(of: name, with: value)
    }
    return try MasterFile.parse(Data(text.utf8))
  }

  @Test func test_theFileWaySettings_areACompleteMasterOfTwoAgentsOnTheFileChannelAlone() throws {
    let master = try settings(0)

    #expect(master.agents.keys.sorted() == ["alice", "bob"], "the two agents")
    #expect(
      master.agents.values.allSatisfy { $0.mode == .file && $0.file != nil && $0.commline == nil },
      "each has a file mailbox and no commline channel")
  }

  @Test func test_theCommlineWaySettings_areACompleteMasterWithAnObserverToken() throws {
    let master = try settings(1)

    #expect(master.agents.keys.sorted() == ["alice", "bob"], "the two agents")
    #expect(
      master.agents.values.allSatisfy { $0.mode == .commline && $0.commline != nil },
      "each has a commline channel")
    #expect(
      master.families["demo"]?.observerTokenFile
        == "/home/reader/.config/agent-mail/observer.token",
      "the family names the observer token that mail-wake needs")
  }

  @Test func test_thePageHoldsExactlyTheTwoSettingsFiles() throws {
    let blocks = try Repository.blocks("json", in: "docs/getting-started.md")

    #expect(blocks.count == 2, "one complete file for each way: \(blocks.count)")
  }

  @Test func test_thePageSaysWhatNeedsTheSettingsFile_andThatCommlineAloneDoesNot() throws {
    let page = try Repository.text("docs/getting-started.md")

    #expect(page.contains("**What needs the settings file.**"), "the paragraph is there")
    #expect(page.contains("`commline` alone does\nnot"), "commline alone does not need it")
    #expect(page.contains("No program makes the file; you write it."), "and nothing makes it")
  }
}
