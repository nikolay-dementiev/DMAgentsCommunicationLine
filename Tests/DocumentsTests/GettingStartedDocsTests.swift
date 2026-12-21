import AgentMailKit
import Foundation
import Testing

/// The page `getting-started.md` makes the settings file with the programs, not by hand.
struct GettingStartedDocsTests {
  @Test func test_thePageHoldsNoHandWrittenSettingsFile() throws {
    let blocks = try Repository.blocks("json", in: "docs/getting-started.md")

    #expect(blocks.isEmpty, "the programs write the file: \(blocks.count)")
  }

  @Test func test_eachWayStartsWithInitAndAddsBothAgents() throws {
    let page = try Repository.text("docs/getting-started.md")

    #expect(
      page.components(separatedBy: "mail-settings init\n").count == 3, "once for each way")
    #expect(
      page.components(separatedBy: "mail-settings add-agent ").count > 4, "two agents each way")
  }

  @Test func test_thePageSaysWhatNeedsTheSettingsFile_andThatCommlineAloneDoesNot() throws {
    let page = try Repository.text("docs/getting-started.md")

    #expect(page.contains("**What needs the settings file.**"), "the paragraph is there")
    #expect(page.contains("`commline` alone does\nnot"), "commline alone does not need it")
    #expect(page.contains("`mail-settings init` makes it"), "and who makes it")
  }
}
