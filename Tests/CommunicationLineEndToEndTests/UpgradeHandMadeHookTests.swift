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

  /// What a person did by hand under 0.3.0: the binding and the entry of the client. The binding
  /// is written as that version left it, not through the built `bind`, whose limit of 10 seconds
  /// for a person's command an overloaded machine can use up.
  fileprivate func bindByHand(tokenFile: String) throws {
    let binding: [String: Any] = [
      "client": "claude-code", "folder": folder("builder").path,
      "commline": [
        "name": "builder", "binary": layout.clientBinary.path, "store": layout.storeFolder.path,
        "token_file": tokenFile,
        "state_dir": home.appendingPathComponent(".local/state/agent-mail/builder").path,
      ],
    ]
    try FileManager.default.createDirectory(
      at: wake.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try JSONSerialization.data(withJSONObject: ["version": 1, "agents": [binding]]).write(to: wake)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: wake.path)
    try FileManager.default.createDirectory(
      at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(handMadeSettings.utf8).write(to: settings)
  }

  /// What the binding of the hand-made entry reaches, counted as its `stop` counts. `check` is
  /// typed by a person and has no hook deadline, which load alone could use up.
  fileprivate func checkOfTheHandMadeBinding() throws -> String {
    let child = try Child(
      hook,
      [
        "check", "--config", wake.path, "--client", "claude-code", "--folder",
        folder("builder").path,
      ])
    try #require(child.waitForExit() == 0, "check: \(child.standardError)")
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
      let told = try world.checkOfTheHandMadeBinding()
      #expect(told == "builder: 1 unhandled\n", "the hand-made binding reaches the mail: \(told)")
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
      let still = try world.checkOfTheHandMadeBinding()
      #expect(still == "builder: 1 unhandled\n", "and it still does: \(still)")
    }
  }
}
