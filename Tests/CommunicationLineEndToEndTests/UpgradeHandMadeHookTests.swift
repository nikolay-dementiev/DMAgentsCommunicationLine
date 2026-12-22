import CommunicationLineInstall
import Foundation
import Testing

extension HookedWorld {
  /// The Claude Code entry of `docs/agent-mail/hooks.md` of 0.3.0 for the `Stop` event, as a person
  /// types it into the settings file, with the person's own key beside it.
  fileprivate var handMadeSettings: String {
    let program = "\(home.path)/Library/Application Support/agent-mail/bin/mail-hook"
    let config = "\(home.path)/.config/agent-mail/wake.json"
    return """
      {
        "model": "keep-me",
        "hooks": {
          "Stop": [
            {
              "hooks": [
                {
                  "type": "command",
                  "command": "\(program)",
                  "args": ["stop", "--client", "claude-code", "--config", "\(config)"],
                  "timeout": 10
                }
              ]
            }
          ]
        }
      }

      """
  }

  fileprivate var settings: URL { home.appendingPathComponent(".claude/settings.json") }
  fileprivate var wake: URL { home.appendingPathComponent(".config/agent-mail/wake.json") }
  private var hook: URL {
    home.appendingPathComponent("Library/Application Support/agent-mail/bin/mail-hook")
  }

  /// What a person did by hand under 0.3.0: the binding by the documented command and the entry of
  /// the client.
  fileprivate func bindByHand(tokenFile: String) throws {
    let child = try Child(
      hook,
      [
        "bind", "--config", wake.path, "--client", "claude-code", "--folder",
        folder("builder").path, "--name", "builder", "--store", layout.storeFolder.path,
        "--token-file", tokenFile, "--commline", layout.clientBinary.path, "--state-dir",
        home.appendingPathComponent(".local/state/agent-mail/builder").path,
      ])
    try #require(child.waitForExit() == 0, "bound: \(child.standardError)")
    try FileManager.default.createDirectory(
      at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(handMadeSettings.utf8).write(to: settings)
  }

  /// Runs the entry of the settings file the way Claude Code does, at the end of a turn.
  fileprivate func stopOfTheHandMadeAgent(session: String) throws -> String {
    let child = try Child(
      hook, ["stop", "--client", "claude-code", "--config", wake.path],
      input: #"{"hook_event_name":"Stop","session_id":""# + session
        + #"","transcript_path":"/t","cwd":""# + folder("builder").path
        + #"","stop_hook_active":false}"#)
    try #require(child.waitForExit() == 0, "stop: \(child.standardError)")
    return child.standardOutput
  }

  fileprivate func stopEntries() throws -> NSArray {
    let document = try JSONSerialization.jsonObject(with: Data(contentsOf: settings))
    let hooks = (document as? [String: Any])?["hooks"] as? [String: Any]
    return try #require(hooks?["Stop"] as? NSArray, "a Stop list")
  }

  fileprivate func boundFolders() throws -> [String] {
    let document = try JSONSerialization.jsonObject(with: Data(contentsOf: wake))
    let list = (document as? [String: Any])?["agents"] as? [[String: Any]]
    return (list ?? []).compactMap { $0["folder"] as? String }
  }
}

struct UpgradeHandMadeHookTests {
  @Test func test_hooksMadeByHandUnder0_3_0_stillWork_andUndoLeavesThem() async throws {
    let world = try await HookedWorld()
    let builder = try await world.installed.addAgent(family: "old", name: "builder")
    let writer = try await world.installed.addAgent(family: "old", name: "writer")
    try FileManager.default.createDirectory(
      at: world.folder("builder"), withIntermediateDirectories: true)
    try await offPool { try world.bindByHand(tokenFile: builder.tokenFile) }
    // The manifest now says that 0.3.0 is installed, so the next install is an upgrade from it.
    let manifest = world.layout.manifestURL
    let listed = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest))
    var document = try #require(listed as? [String: Any])
    document["product_version"] = "0.3.0"
    try JSONSerialization.data(withJSONObject: document).write(to: manifest)

    _ = try await world.installed.install()

    let sent = try await world.installed.run(
      ["send", "--to", builder.principalID, "--subject", "s", "--body", "b"],
      tokenFile: writer.tokenFile)
    try #require(sent.status == 0, "sent: \(sent.err)")
    try await offPool {
      let told = try world.stopOfTheHandMadeAgent(session: "before")
      #expect(told.contains(#""decision":"block""#), "the hand-made entry is answered: \(told)")
      let stop = try world.stopEntries()
      let handMade = world.handMadeSettings.components(separatedBy: "\n        ]\n")[0]

      try world.planApplyAndLink()
      let (status, errors) = try world.run(["setup", "undo", "--plan", world.planPath])

      // The entries that link added for the other events stay: the hand-made binding is of the
      // same client and runs through them.
      #expect(status == 17, "undone, with something kept: \(status) \(errors)")
      #expect(
        try world.boundFolders().map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
          == [world.folder("builder").resolvingSymlinksInPath().path],
        "only the binding made by hand is left")
      let after = try String(contentsOf: world.settings, encoding: .utf8)
      #expect(after.hasPrefix(handMade), "what the person typed is byte for byte: \(after)")
      #expect(try world.stopEntries() == stop, "the hand-made Stop entry is there once")
      let still = try world.stopOfTheHandMadeAgent(session: "after")
      #expect(still.contains(#""decision":"block""#), "and it still works: \(still)")
    }
  }
}
