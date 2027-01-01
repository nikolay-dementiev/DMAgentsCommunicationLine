import CommunicationLineSetup
import Foundation
import Testing

/// A home with one agent bound to a project folder, its hook in place.
private struct ReadinessWorld {
  let home: URL
  let store: String
  let folder: String

  init() throws {
    home = FileManager.default.temporaryDirectory
      .appendingPathComponent("ready-\(UUID().uuidString.prefix(8))", isDirectory: true)
    store = home.path + "/Library/Application Support/commline/store"
    folder = home.path + "/project"
    let bin = home.path + "/Library/Application Support/commline/bin"
    for path in [bin, folder + "/.claude", home.path + "/.claude"] {
      try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }
    try write(bin + "/commline-starter", "program")
    try bind([commline()])
    try hook(in: folder + "/.claude/settings.json")
  }

  func write(_ path: String, _ text: String) throws {
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
  }

  func commline(client: String = "claude-code", token: String = "mine", store other: String? = nil)
    -> [String: Any]
  {
    [
      "client": client, "folder": folder,
      "commline": [
        "name": "reader", "binary": "/bin/commline", "store": other ?? store,
        "token_file": home.path + "/" + token, "state_dir": home.path + "/state",
      ],
    ]
  }

  func bind(_ agents: [[String: Any]]) throws {
    let data = try JSONSerialization.data(withJSONObject: ["version": 1, "agents": agents])
    try write(home.path + "/.config/agent-mail/wake.json", String(decoding: data, as: UTF8.self))
  }

  /// The entries setup writes, without the events named in `without`.
  func hook(in path: String, without: Set<String> = []) throws {
    var hooks: [String: Any] = [:]
    for entry in try HookEntries.of(.claudeCode, home: home.path)
    where !without.contains(entry.event) {
      hooks[entry.event] = [try JSONSerialization.jsonObject(with: entry.entry)]
    }
    let data = try JSONSerialization.data(withJSONObject: ["hooks": hooks])
    try write(path, String(decoding: data, as: UTF8.self))
  }

  /// The token file `mine` stands for the agent asked about.
  func check(managed: [String] = []) throws -> [String] {
    try WakeReadiness(home: home, files: DiskFileProbe(), store: store, managedSettings: managed)
      .check(agentID: "id-1", name: "reader") { path in
        path.hasSuffix("/mine") ? "id-1" : "id-2"
      }
  }

  func refusal(managed: [String] = []) -> String? {
    do {
      _ = try check(managed: managed)
      return nil
    } catch let refusal as WakeReadiness.Refusal {
      return refusal.code
    } catch {
      return "\(error)"
    }
  }
}

struct WakeReadinessTests {
  @Test func test_anAgentWithItsHookAndMailbox_isReadyInItsFolder() throws {
    let world = try ReadinessWorld()

    #expect(try world.check() == [world.folder], "the folder it is bound to")
  }

  @Test func test_withoutACommlineMailboxOfItsOwnInThisStore_isRefused() throws {
    let world = try ReadinessWorld()

    try world.bind([])
    #expect(world.refusal() == "no_mailbox", "nothing bound")
    try world.bind([world.commline(token: "another")])
    #expect(world.refusal() == "no_mailbox", "the token is another agent's")
    try world.bind([world.commline(store: "/elsewhere/store")])
    #expect(world.refusal() == "no_mailbox", "another store")
    try world.bind([world.commline(client: "codex")])
    #expect(world.refusal() == "not_claude_code", "a client that cannot be woken")
  }

  @Test func test_aFileMailboxBesideIt_isRefused() throws {
    let world = try ReadinessWorld()
    try world.bind([
      world.commline(),
      [
        "client": "claude-code", "folder": world.home.path + "/other",
        "facade": ["name": "reader"],
      ],
    ])

    #expect(world.refusal() == "file_mailbox", "its mail would not all be seen")
  }

  @Test(arguments: [
    "SessionStart", "UserPromptSubmit", "Stop", "SessionEnd", "Interrupt", "StopFailure",
  ])
  func test_aHookThatLacksAnEvent_isRefused(event: String) throws {
    let world = try ReadinessWorld()
    try world.hook(in: world.folder + "/.claude/settings.json", without: [event])

    #expect(world.refusal() == "hook_missing", "\(event)")
  }

  @Test func test_eventsSpreadOverTheSettingsFiles_count() throws {
    let world = try ReadinessWorld()
    try world.hook(in: world.folder + "/.claude/settings.json", without: ["Stop"])
    try world.hook(in: world.home.path + "/.claude/settings.json")

    #expect(world.refusal() == nil, "the client runs the hooks of all of them")
  }

  @Test func test_hooksTurnedOff_areRefused() throws {
    let world = try ReadinessWorld()
    try world.write(world.folder + "/.claude/settings.local.json", #"{"disableAllHooks":true}"#)

    #expect(world.refusal() == "hooks_off", "no report would come")
  }

  @Test(arguments: ["hold", "refuse"])
  func test_aSettingThatKeepsMessagesOut_isRefused(value: String) throws {
    let world = try ReadinessWorld()
    let setting = #"{"crossSessionInbound":"\#(value)"}"#
    let managed = world.home.path + "/managed.json"

    try world.write(world.home.path + "/.claude/settings.json", setting)
    #expect(world.refusal() == "inbound_refused", "in the settings of the person")
    try world.write(world.home.path + "/.claude/settings.json", "{}")
    try world.write(managed, setting)
    #expect(world.refusal(managed: [managed]) == "inbound_refused", "in managed settings")
  }

  @Test func test_aSettingsFileThatCannotBeRead_isRefused() throws {
    let world = try ReadinessWorld()
    try world.write(world.home.path + "/.claude/settings.json", "not json")

    #expect(world.refusal() == "settings_unreadable", "what it says is not known")
  }

  @Test func test_withoutTheProgram_isRefused() throws {
    let world = try ReadinessWorld()
    try FileManager.default.removeItem(
      atPath: world.home.path + "/Library/Application Support/commline/bin/commline-starter")

    #expect(world.refusal() == "program_missing", "nothing would wake")
  }
}
