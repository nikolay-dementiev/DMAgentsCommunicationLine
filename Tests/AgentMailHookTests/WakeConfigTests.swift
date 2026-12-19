import AgentMailAdapters
import AgentMailHook
import AgentMailTestSupport
import AgentMailWakeState
import Foundation
import Testing

private func facade(
  _ folder: String, name: String = "builder", client: ClientKind = .claudeCode
) -> WakeBinding {
  WakeBinding(
    client: client, folder: folder,
    agent: .facade(name: name, settingsDir: "/abs/cfg", stateDir: nil))
}

private let commline = WakeBinding(
  client: .codex, folder: "/abs/other",
  agent: .commline(
    name: "reviewer", binary: "/abs/commline", store: "/abs/store", tokenFile: "/abs/token",
    stateDir: "/abs/state"))

struct WakeConfigFormatTests {
  private func parse(_ agents: String, version: String = "1") throws -> WakeConfig {
    try WakeConfig.parse(Data("{\"version\":\(version),\"agents\":[\(agents)]}".utf8))
  }

  private let entry = #"{"client":"claude-code","folder":"/a","facade":{"name":"builder"}}"#

  @Test func test_encodedConfig_parsesBackToTheSameBindings() throws {
    let config = WakeConfig(agents: [facade("/abs/project"), commline])

    #expect(try WakeConfig.parse(config.encoded()) == config, "round trip")
  }

  @Test func test_notifications_surviveARoundTrip() throws {
    var config = WakeConfig(agents: [facade("/abs/project")])
    config.notifications.pausedFamilies["fam"] = .forever
    config.notifications.detail = .minimal

    let back = try WakeConfig.parse(config.encoded())

    #expect(back.notifications == config.notifications, "pauses and detail")
    #expect(back.notificationsFault == nil, "nothing is wrong")
  }

  @Test func test_brokenNotifications_doNotRefuseTheFile_andAreKeptAsTheyWere() throws {
    let text = """
      {"version":1,"agents":[\(entry)],"notifications":{"detail":"loud","paused":{"all":"x"}}}
      """

    let config = try WakeConfig.parse(Data(text.utf8))

    #expect(config.agents.count == 1, "the hook still finds its binding")
    #expect(config.notificationsFault != nil, "the fault is known to the one who writes")
    #expect(config.notifications == NotificationSettings(), "nothing is paused by a broken field")
    let written = try String(decoding: config.encoded(), as: UTF8.self)
    #expect(written.contains("loud"), "a rewrite of the file does not erase what it cannot read")
  }

  @Test func test_unknownTopLevelKeys_arePreserved() throws {
    let text = """
      {"version":1,"agents":[\(entry)],"future":{"a":[1,2,{"b":null}]},"flag":true}
      """

    let written = try WakeConfig.parse(Data(text.utf8)).encoded()

    let object = try #require(
      JSONSerialization.jsonObject(with: written) as? [String: Any], "an object")
    #expect(object["flag"] as? Bool == true, "a plain value")
    #expect((object["future"] as? [String: Any])?["a"] != nil, "a nested value")
  }

  @Test func test_minimalFacadeEntry_hasNoFolders() throws {
    let agents = try parse(entry).agents

    #expect(
      agents[0].agent == .facade(name: "builder", settingsDir: nil, stateDir: nil), "\(agents)")
  }

  @Test(arguments: [
    #"{"client":"cursor","folder":"/a","facade":{"name":"b"}}"#,
    #"{"client":"codex","folder":"rel","facade":{"name":"b"}}"#,
    #"{"client":"codex","folder":"/a\nb","facade":{"name":"b"}}"#,
    #"{"client":"codex","folder":"/a"}"#,
    #"{"client":"codex","folder":"/a","facade":{"name":".b"}}"#,
    #"{"client":"codex","folder":"/a","facade":{"name":"-b"}}"#,
    #"{"client":"codex","folder":"/a","facade":{"name":"a/b"}}"#,
    #"{"client":"codex","folder":"/a","facade":{"name":"b\u0007"}}"#,
    #"{"client":"codex","folder":"/a","facade":{"name":"b","state_dir":"rel"}}"#,
    #"{"client":"codex","folder":"/a","commline":{"name":"b","binary":"/b","store":"/s"}}"#,
    """
    {"client":"codex","folder":"/a","facade":{"name":"b"},"commline":{"name":"b","binary":"/b",\
    "store":"/s","token_file":"/t","state_dir":"/d"}}
    """,
  ])
  func test_brokenEntry_refusesTheFile(entry broken: String) {
    #expect(throws: (any Error).self) { try parse("\(entry),\(broken)") }
  }

  @Test func test_twoEntriesForOneClientAndFolder_refuseTheFile() {
    #expect(throws: (any Error).self) { try parse("\(entry),\(entry)") }
  }

  @Test(arguments: ["2", "\"1\"", "null"])
  func test_otherVersion_refusesTheFile(version: String) {
    #expect(throws: (any Error).self) { try parse(entry, version: version) }
  }
}

struct WakeConfigStoreTests {
  private let folder = TemporaryFolder()

  private var path: String { folder.file("wake.json") }
  private var store: WakeConfigStore { WakeConfigStore(path: path) }

  private func mode(_ path: String) -> mode_t {
    var info = stat()
    return lstat(path, &info) == 0 ? info.st_mode & 0o7777 : 0
  }

  private func makeDirectory(_ name: String) throws -> String {
    let made = folder.file(name)
    try FileManager.default.createDirectory(atPath: made, withIntermediateDirectories: true)
    return made
  }

  @Test func test_update_createsAPrivateFileThatLoadsBack() throws {
    try store.update { $0.agents.append(facade("/abs/project")) }

    #expect(try store.load()?.agents == [facade("/abs/project")], "read back")
    #expect(mode(path) == 0o600, "private")
  }

  @Test func test_load_ofAMissingFile_isNil() throws {
    #expect(try store.load() == nil, "nothing is bound")
  }

  @Test func test_load_refusesAFileThatOthersCanWrite() throws {
    try store.update { $0.agents.append(facade("/abs/project")) }
    try FileManager.default.setAttributes([.posixPermissions: 0o620], ofItemAtPath: path)

    #expect(throws: (any Error).self) { try store.load() }
  }

  @Test func test_load_refusesALinkAndAFolderThatOthersCanWrite() throws {
    try store.update { $0.agents.append(facade("/abs/project")) }
    let link = folder.file("link.json")
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)

    #expect(throws: (any Error).self) { try WakeConfigStore(path: link).load() }
    try FileManager.default.setAttributes([.posixPermissions: 0o770], ofItemAtPath: folder.path)
    #expect(throws: (any Error).self, "folder") { try store.load() }
  }

  /// Characters that reorder or break a shown line without being control characters.
  @Test(arguments: ["\u{202E}", "\u{2028}", "\u{2029}", "\u{200B}"])
  func test_check_refusesInvisibleCharacters(mark: String) {
    #expect(throws: (any Error).self, "path") { try WakeConfig.check(path: "/a\(mark)b") }
    #expect(throws: (any Error).self, "name") { try WakeConfig.check(name: "a\(mark)b") }
  }

  /// The command is shown between backticks.
  @Test func test_check_refusesABacktick() {
    #expect(throws: (any Error).self, "path") { try WakeConfig.check(path: "/a`b") }
    #expect(throws: (any Error).self, "name") { try WakeConfig.check(name: "a`b") }
  }

  @Test func test_binding_doesNotFollowABoundFolderThatBecameALink() throws {
    let project = try makeDirectory("project")
    let other = try makeDirectory("other")
    let config = WakeConfig(agents: [facade(project)])
    try FileManager.default.removeItem(atPath: project)
    try FileManager.default.createSymbolicLink(atPath: project, withDestinationPath: other)

    #expect(config.binding(client: .claudeCode, directory: other) == nil, "another project")
  }

  @Test func test_binding_isFoundForExactlyThatFolder() throws {
    let project = try makeDirectory("project")
    let child = try makeDirectory("project/child")
    let link = folder.file("alias")
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: project)
    let config = WakeConfig(agents: [facade(project)])

    #expect(config.binding(client: .claudeCode, directory: project) != nil, "itself")
    #expect(config.binding(client: .claudeCode, directory: link) != nil, "the same folder")
    #expect(config.binding(client: .claudeCode, directory: child) == nil, "not a child")
    #expect(config.binding(client: .claudeCode, directory: folder.path) == nil, "not the parent")
    #expect(config.binding(client: .codex, directory: project) == nil, "not another client")
  }
}
