import CommunicationLineCLI
import CommunicationLineWire
import Foundation
import Testing

/// The agent entry point runs outside a client's sandbox, so what it refuses is a security
/// boundary: it does the mail of one agent and touches no file.
struct AgentEntryTests {
  private static let usage = CommandExitStatus.usage.rawValue
  private static let tokenInput = CommandExitStatus.tokenInput.rawValue

  private static let allowed: [(words: [String], operation: String)] = [
    (["send", "--to", "p1", "--subject", "s", "--body", "b"], "send"),
    (["inbox"], "inbox"), (["read", "m1"], "read"), (["acknowledge", "m1"], "acknowledge"),
    (["wait", "--timeout", "1"], "wait"), (["whoami"], "whoami"),
  ]

  @Test func test_theSixCommandsOfAnAgent_askWhoTheKeyIsAndThenDoTheirWork() throws {
    let store = try AgentStoreFixture()
    defer { store.remove() }
    for command in Self.allowed {
      let harness = AgentEntryHarness()

      _ = harness.run(store.prefix() + command.words)

      #expect(
        harness.operations == ["whoami", command.operation], "\(command.words) is carried out")
      #expect(
        harness.connection.requests.allSatisfy { $0.token == AgentStoreFixture.token },
        "\(command.words) is asked with the key of the prefix")
    }
  }

  @Test func test_aBodyThatLooksLikeAnOption_isSentAsText() throws {
    let store = try AgentStoreFixture()
    defer { store.remove() }
    let harness = AgentEntryHarness()
    let send = ["send", "--to", "p1", "--to", "p2", "--subject", "-h", "--body", "--token-file"]

    _ = harness.run(store.prefix() + send)

    let sent = harness.connection.requests.last?.arguments
    #expect(sent?["body"] == .string("--token-file"), "the body is kept as it was given")
    #expect(sent?["subject"] == .string("-h"), "so is the subject")
    #expect(sent?["to"] == .array([.string("p1"), .string("p2")]), "--to may be repeated")
  }

  @Test func test_everyOtherCommand_isRefusedBeforeAnythingIsAsked() throws {
    let store = try AgentStoreFixture()
    defer { store.remove() }
    let commands: [[String]] = [
      [], ["help"], ["principal", "list"], ["owner", "init"], ["health"], ["events"],
      ["credential", "issue", "p1"], ["setting", "get", "k"], ["autostart", "stop"],
      ["agent", "add"], ["install"], ["presence", "report"], ["frobnicate"],
    ]
    for command in commands {
      let harness = AgentEntryHarness()

      let status = harness.run(store.prefix() + command)

      #expect(status == Self.usage, "\(command) is refused")
      #expect(harness.connection.requests.isEmpty, "\(command) asked nothing")
    }
  }

  @Test func test_aFileOptionAnUnknownOrARepeatedOne_isRefusedBeforeTheKeyIsRead() {
    let missing = ["--store", "/tmp/cle-none", "--token-file", "/tmp/cle-none/agents/k"]
    let send = ["send", "--to", "p1", "--subject", "s", "--body", "b"]
    let commands: [[String]] = [
      ["send", "--to", "p1", "--subject", "s", "--body-file", "/etc/hosts"],
      send + ["--token-out", "/tmp/x"], send + ["--body", "c"], send + ["--subject", "t"],
      send + ["--token-file", "/tmp/y"], send + ["--store", "/tmp/z"],
      send + ["--socket", "/tmp/s"], send + ["--home", "/tmp/h"], send + ["extra"],
      ["send", "--to", "p1", "--subject", "s", "--body=b"], ["send", "--to", "p1", "--subject"],
      ["inbox", "--follow"], ["inbox", "--json", "--json"], ["read"], ["read", "a", "b"],
      ["read", "--json"], ["whoami", "--all"], ["wait", "--out", "/tmp/o"],
    ]
    for command in commands {
      let harness = AgentEntryHarness()

      let status = harness.run(missing + command)

      #expect(status == Self.usage, "\(command) is refused as a command line, not as a key")
      #expect(harness.connection.requests.isEmpty, "\(command) asked nothing")
    }
  }

  @Test func test_aCommandLineThatDoesNotStartWithTheStoreAndTheKey_isRefused() throws {
    let store = try AgentStoreFixture()
    defer { store.remove() }
    let commands: [[String]] = [
      ["inbox"], ["inbox"] + store.prefix(),
      ["--token-file", store.key, "--store", store.folder, "inbox"],
      ["--store", store.folder, "inbox"],
      ["--store", "relative", "--token-file", store.key, "inbox"],
      ["--store", store.folder, "--token-file", "agents/a1.token", "inbox"],
      ["--socket", store.folder + "/commline.sock", "--token-file", store.key, "inbox"],
    ]
    for command in commands {
      // A key on standard input is not a way around the prefix.
      let harness = AgentEntryHarness(stdin: AgentStoreFixture.token)

      let status = harness.run(command)

      #expect(status == Self.usage, "\(command) is refused")
      #expect(harness.connection.requests.isEmpty, "\(command) asked nothing")
    }
  }

  @Test func test_aKeyOutsideTheFolderOfAgentKeys_isRefusedAndNeverSent() throws {
    let store = try AgentStoreFixture()
    defer { store.remove() }
    let owner = store.folder + "/owner.token"
    try store.write("tok-owner-0123456789", to: owner)
    try FileManager.default.createDirectory(
      atPath: store.agents + "/below", withIntermediateDirectories: false)
    try store.write("tok-below-0123456789", to: store.agents + "/below/k.token")
    try FileManager.default.createSymbolicLink(
      atPath: store.agents + "/link.token", withDestinationPath: owner)
    let keys = [
      owner, store.agents + "/../owner.token", store.agents + "/below/k.token",
      store.agents + "/link.token", store.agents + "/absent.token",
    ]
    for key in keys {
      let harness = AgentEntryHarness()

      let status = harness.run(store.prefix(key: key) + ["inbox"])

      #expect(status == Self.tokenInput, "\(key) is refused as a key")
      #expect(harness.connection.requests.isEmpty, "\(key) was sent nowhere")
    }
  }

  @Test func test_aFolderOfAgentKeysThatLinksElsewhere_isRefused() throws {
    let store = try AgentStoreFixture()
    let other = try AgentStoreFixture()
    defer {
      store.remove()
      other.remove()
    }
    try FileManager.default.removeItem(atPath: store.agents)
    try FileManager.default.createSymbolicLink(
      atPath: store.agents, withDestinationPath: other.agents)
    let harness = AgentEntryHarness()

    let status = harness.run(store.prefix() + ["inbox"])

    #expect(status == Self.tokenInput, "the key is not in this store")
    #expect(harness.connection.requests.isEmpty, "nothing was asked")
  }

  @Test func test_theKeyOfAnOwnerObserverOrStarter_isRefusedWhereverItLies() throws {
    let store = try AgentStoreFixture()
    defer { store.remove() }
    for kind in ["owner", "observer", "starter", ""] {
      let harness = AgentEntryHarness(kind: kind)

      let status = harness.run(store.prefix() + ["inbox"])

      #expect(status == Self.tokenInput, "a key of kind \(kind) is refused")
      #expect(harness.operations == ["whoami"], "nothing but who it is was asked for \(kind)")
    }
  }

  @Test func test_waitUntilMail_goesOnWhenTheServiceIsAwayAtItsStart() throws {
    let store = try AgentStoreFixture()
    defer { store.remove() }
    let harness = AgentEntryHarness(unreachableFor: 2) { _ in
      .success(.object(["outcome": .string("mail")]))
    }

    let status = harness.run(store.prefix() + ["wait", "--until-mail"])

    #expect(status == CommandExitStatus.success.rawValue, "the wait ends with mail")
    #expect(
      harness.operations == ["whoami", "whoami", "whoami", "wait"],
      "who the key is was asked until the service answered")
  }
}
