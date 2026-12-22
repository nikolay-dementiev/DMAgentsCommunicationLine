import CommunicationLineSetup
import Foundation
import Testing

/// The entries setup writes are the ones the hook's own page tells a person to write.
struct HookEntriesTests {
  private func documented(_ heading: String, home: String) throws -> [String: Any] {
    let page = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("docs/agent-mail/hooks.md")
    let text = try String(contentsOf: page, encoding: .utf8)
    let section = try #require(text.components(separatedBy: heading).dropFirst().first, "a part")
    let block = try #require(
      section.components(separatedBy: "```json\n").dropFirst().first?
        .components(separatedBy: "\n```").first, "its example")
    let json = block.replacingOccurrences(of: "<home>", with: home)
    return try #require(
      try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], "an object")
  }

  @Test(arguments: [
    (HookClient.claudeCode, "### Claude Code"), (HookClient.codex, "### Codex"),
    (HookClient.copilot, "### Copilot CLI"),
  ])
  func test_theEntries_areTheDocumentedOnes(client: HookClient, heading: String) throws {
    let home = "/tmp/x y"
    let entries = try HookEntries.of(client, home: home)

    let page = try documented(heading, home: home)
    let hooks = try #require(page["hooks"] as? [String: [Any]], "events")
    #expect(Set(entries.map(\.event)) == Set(hooks.keys), "every event and no other")
    for item in entries {
      let (event, entry) = (item.event, item.entry)
      let written = try JSONSerialization.jsonObject(with: entry) as? NSDictionary
      #expect(written == hooks[event]?.first as? NSDictionary, "\(event)")
    }
  }

  @Test(arguments: ["/tmp/o'neil", "/tmp/a\\b", "/tmp/a\nb"])
  func test_aHomeThatCannotBeQuoted_isRefused(home: String) {
    #expect(throws: HookEntries.Refusal.self, "\(home)") {
      try HookEntries.of(.codex, home: home)
    }
  }

  @Test(arguments: [HookClient.claudeCode, .codex, .copilot])
  func test_aFileThatNamesTheHook_isRecognised(client: HookClient) throws {
    let entries = try HookEntries.of(client, home: "/h")
    let list = entries.map { "\"\($0.event)\":[\(String(decoding: $0.entry, as: UTF8.self))]" }
    let file = Data("{\"hooks\":{\(list.joined(separator: ","))}}".utf8)

    #expect(HookEntries.named(in: file, by: client), "it runs mail-hook")
    #expect(
      !HookEntries.named(in: Data(#"{"note":"mail-hook"}"#.utf8), by: client), "a word is not")
    let elsewhere = "{\"other\":{\(list.joined(separator: ","))}}"
    #expect(
      !HookEntries.named(in: Data(elsewhere.utf8), by: client), "outside hooks it runs nothing")
  }

  @Test(arguments: [
    (HookClient.claudeCode, "~/Library/x/agent-mail/bin/mail-hook stop --client claude-code"),
    (.codex, "/x/agent-mail/bin/mail-hook stop --client codex"),
    (.copilot, "mail-hook stop --client copilot-cli"),
  ])
  func test_anEntryWrittenByHand_isSeen(client: HookClient, line: String) throws {
    let key = client == .copilot ? "bash" : "command"
    let entry =
      client == .copilot ? #"{"\#(key)":"\#(line)"}"# : #"{"hooks":[{"\#(key)":"\#(line)"}]}"#
    let file = Data(#"{"hooks":{"Stop":[\#(entry)]}}"#.utf8)

    #expect(HookEntries.named(in: file, by: client), "some hook here runs mail-hook")
  }

  @Test(arguments: ["/tools/mail-hook-notes/run.sh", "/x/my-mail-hooks", "echo mailhook"])
  func test_aNameThatOnlyHoldsTheWord_isNotTheHook(command: String) {
    let file = Data(#"{"hooks":{"Stop":[{"hooks":[{"command":"\#(command)"}]}]}}"#.utf8)

    #expect(!HookEntries.named(in: file, by: .claudeCode), "it runs something else")
  }
}
