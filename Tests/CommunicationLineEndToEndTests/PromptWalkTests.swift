import Foundation
import Testing

/// What `docs/setup.md` lists under "What stays after undo".
private func mayStay(_ file: String) -> Bool {
  [
    "Library/Application Support/commline/", "Library/Application Support/agent-mail/",
    "Library/LaunchAgents/", ".config/agent-mail/",
    ".local/state/agent-mail/", "mail/",
  ].contains { file.hasPrefix($0) }
}

struct PromptWalkTests {
  /// Plan, apply, link, doctor, round trip where asked, undo: each command of the prompt.
  private func walk(
    _ walk: PromptWalk, answers: String, roundTrip: Bool, kept: String? = nil,
    check: () throws -> Void
  ) throws {
    let before = try walk.files()
    try Data(answers.utf8).write(
      to: walk.repository.url.appendingPathComponent("work/answers.json"))
    for line in try walk.lines(["Discover"], projects: [walk.home.path + "/projects"])
      + walk.lines(["Setup by the tools"])
    {
      let result = try walk.run(line)
      try #require(result.status == 0, "\(line): \(result.output)\(result.errors)")
      // A cursor that was never written is the normal state of an agent that setup just made.
      #expect(!result.errors.contains("every entry is shown"), "\(line): \(result.errors)")
    }
    for line in try walk.lines(["Doctor"]) where roundTrip || !line.contains("--round-trip") {
      let result = try walk.run(line)
      try #require(result.status == 0, "\(line): \(result.output)\(result.errors)")
    }
    try check()
    for line in try walk.lines(["Undo"]) where line.first == "setup" {
      let result = try walk.run(line)
      // 17: done, and something is kept, which undo names.
      let expected: Int32 = kept == nil || line.contains("--dry-run") ? 0 : 17
      try #require(result.status == expected, "\(line): \(result.output)\(result.errors)")
      if let kept, !line.contains("--dry-run") {
        #expect(result.output.contains(kept), "undo names what it keeps: \(result.output)")
      }
    }
    let again = try walk.run(["setup", "doctor"])
    // While something is kept, the run stays partly undone and the doctor says so.
    let told = kept == nil ? "Nothing was set up" : "is partly undone"
    #expect(again.output.contains(told), "\(again.output)\(again.errors)")

    let after = try walk.files()
    // An install that was there goes on writing its own files; everything else is untouched.
    for (file, bytes) in before where !mayStay(file) {
      #expect(after[file] == bytes, "as before: \(file)")
    }
    let left = after.keys.filter { before[$0] == nil && !mayStay($0) }
    #expect(left.isEmpty, "only what is listed: \(left)")
    // An agent that was taken back leaves no settings script behind.
    let scripts = after.keys.filter { $0.contains("agents_settings_") && $0.hasSuffix(".sh") }
    #expect(kept != nil || scripts.isEmpty, "\(scripts)")
  }

  private func project(_ walk: PromptWalk, _ name: String) throws -> String {
    let folder = walk.home.appendingPathComponent("projects/\(name)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("# \(name)\n".utf8).write(to: folder.appendingPathComponent("CLAUDE.md"))
    return folder.path
  }

  private func agent(_ name: String, _ client: String, _ folder: String, hook: Bool) -> String {
    // The file the prompt names for that client.
    let file =
      [
        "codex": "AGENTS.override.md", "copilot-cli": ".github/copilot-instructions.md",
      ][client] ?? "CLAUDE.local.md"
    return #"{"name":"\#(name)","client":"\#(client)","folder":"\#(folder)","#
      + #""instruction_file":"\#(folder)/\#(file)""# + (hook ? #","hook":true"# : "") + "}"
  }

  @Test(arguments: [false, true])
  func test_newMailInTheDatabase_twoAgentsAndAHook_andNothingLeftButWhatIsListed(
    commlineRuns: Bool
  ) async throws {
    let walk = try PromptWalk()
    // Somebody may have installed commline before: the prompt is followed all the same.
    if commlineRuns { _ = try await walk.installed.install() }
    let agents = [
      agent("builder", "claude-code", try project(walk, "builder"), hook: true),
      agent("reviewer", "codex", try project(walk, "reviewer"), hook: true),
      agent("helper", "copilot-cli", try project(walk, "helper"), hook: true),
    ]
    // The person makes the folder the plan names, as the prompt asks.
    try FileManager.default.createDirectory(
      atPath: walk.home.path + "/projects/helper/.github", withIntermediateDirectories: true)
    let answers =
      #"{"version":1,"channel":"commline","groups":[{"name":"demo","agents":["#
      + agents.joined(separator: ",") + #"]}],"reads":[{"reader":"reviewer","agent":"builder"}]}"#

    try await offPool {
      try self.walk(walk, answers: answers, roundTrip: true) {
        let block = try String(
          contentsOfFile: walk.home.path + "/projects/builder/CLAUDE.local.md", encoding: .utf8)
        #expect(block.contains("through commline"), "the agent is told how to read its mail")
        for file in [
          ".claude/settings.json", ".codex/hooks.json", ".copilot/hooks/agent-mail.json",
        ] {
          let made = FileManager.default.fileExists(atPath: walk.home.path + "/" + file)
          #expect(made, "link made \(file), so that undo has something to take away")
        }
      }
    }
  }

  /// The person names the agents and takes every default.
  @Test func test_theAgentsAlone_withTheDefaults_getMail() async throws {
    let walk = try PromptWalk()
    let agents = [
      agent("builder", "claude-code", try project(walk, "builder"), hook: false),
      agent("reviewer", "codex", try project(walk, "reviewer"), hook: false),
    ]
    let answers =
      #"{"version":1,"channel":"commline","groups":[{"name":"demo","agents":["#
      + agents.joined(separator: ",") + "]}]}"

    try await offPool {
      try self.walk(walk, answers: answers, roundTrip: false) {}
    }
  }

  @Test func test_newMailInMailboxFiles_andNothingLeftButWhatIsListed() async throws {
    let walk = try PromptWalk()
    let agents = [
      agent("builder", "claude-code", try project(walk, "builder"), hook: false),
      agent("reviewer", "codex", try project(walk, "reviewer"), hook: false),
    ]
    let answers =
      #"{"version":1,"channel":"file","mailbox_folder":"\#(walk.home.path)/mail","#
      + #""groups":[{"name":"demo","agents":["# + agents.joined(separator: ",") + "]}]}"

    try await offPool {
      try self.walk(walk, answers: answers, roundTrip: true, kept: "(it holds mail)") {}
    }
  }

  /// A second home of an account that runs commline: the whole file-channel way still works.
  @Test func test_besideACommlineOfAnotherHome_theFileChannelGoesAllTheWay() async throws {
    let walk = try PromptWalk()
    walk.installed.launchd.holdsAnotherHome()
    let agents = [
      agent("builder", "claude-code", try project(walk, "builder"), hook: true),
      agent("reviewer", "codex", try project(walk, "reviewer"), hook: false),
    ]
    let answers =
      #"{"version":1,"channel":"file","mailbox_folder":"\#(walk.home.path)/mail","#
      + #""groups":[{"name":"demo","agents":["# + agents.joined(separator: ",") + "]}]}"

    try await offPool {
      try self.walk(walk, answers: answers, roundTrip: true, kept: "(it holds mail)") {}
    }
    #expect(walk.installed.launchd.calls.isEmpty, "launchd was told nothing")
  }

  @Test func test_anExistingMailbox_isUsedAsItIs_andNoLineOfItChanges() async throws {
    let walk = try PromptWalk()
    let folder = try project(walk, "shop")
    let mailbox = folder + "/MAILBOX.md"
    let old = "# Mail\n\n## 2026-01-05 10:00 [HEAD -> BUILDER: NOTE] first\n\nKeep this line.\n"
    try Data(old.utf8).write(to: URL(fileURLWithPath: mailbox))
    let answers =
      #"{"version":1,"channel":"file","groups":[{"name":"shop","agents":["#
      + agent("builder", "claude-code", folder, hook: false) + #"]}],"mailboxes":[{"path":""#
      + mailbox + #"","group":"shop","use":"register","roles":{"builder":"BUILDER"}}]}"#

    try await offPool {
      // The mailbox has a message nobody read, so the agent stays in the mail settings.
      try self.walk(
        walk, answers: answers, roundTrip: false, kept: "builder stays in the mail settings"
      ) {
        let now = try String(contentsOfFile: mailbox, encoding: .utf8)
        #expect(now == old, "not one line of the mailbox is changed")
      }
    }
  }
}
