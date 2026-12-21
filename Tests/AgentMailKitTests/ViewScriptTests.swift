import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

@Suite struct ViewScriptTests {
  private let folder = TemporaryFolder()
  private var settingsDir: String { folder.file("settings") }

  private func plant(_ data: Data = MasterFixture.data(), agents: [String] = ["alice", "bob"])
    throws
  {
    try FileManager.default.createDirectory(
      atPath: settingsDir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try data.write(to: URL(fileURLWithPath: "\(settingsDir)/agents_settings.json"))
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: "\(settingsDir)/agents_settings.json")
    for name in agents {
      let path = "\(settingsDir)/agents_settings_\(name).sh"
      try ViewScript.text(agent: name).write(toFile: path, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }
  }

  struct Output {
    let status: Int32
    let stdout: String
    let stderr: String
    let seconds: Double
  }

  /// Runs the script the way the facade does: by path under `/bin/bash`, with a bare environment
  /// and from a folder that is not the settings folder.
  private func run(_ agent: String) async throws -> Output {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [
      "-i", "PATH=/usr/bin:/bin", "/bin/bash", "\(settingsDir)/agents_settings_\(agent).sh",
    ]
    process.currentDirectoryURL = URL(fileURLWithPath: "/")
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    let started = Date()
    let child = process
    try child.run()
    // The time is taken on the thread that waits for the child, so a busy concurrency pool is not
    // counted as time of the script.
    let (outData, errData, seconds) = await OffPool.blocking { () -> (Data, Data, TimeInterval) in
      let (outData, errData) = Blocking.collect(child, out: out, err: err)
      return (outData, errData, Date().timeIntervalSince(started))
    }
    return Output(
      status: process.terminationStatus, stdout: String(decoding: outData, as: UTF8.self),
      stderr: String(decoding: errData, as: UTF8.self),
      seconds: seconds)
  }

  private func document(_ output: Output) throws -> [String: Any] {
    try #require(
      try JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any],
      "stdout is a JSON object")
  }

  // MARK: - Output

  @Test func theScriptPrintsTheFacadesDocumentForItsAgent() async throws {
    try plant()
    let output = try await run("alice")
    #expect(output.status == 0, "exit 0: \(output.stderr)")
    let settings = try AgentSettings.parse(Data(output.stdout.utf8))
    #expect(settings.agent == "alice", "the agent")
    #expect(settings.mode == .file, "its mode")
    #expect(settings.file?.role == "ALPHA", "its file channel")
    #expect(settings.commline?.principalID == "pid-alice", "its commline channel")
    #expect(settings.peers.map(\.name) == ["bob"], "the address book holds the other agent")
    #expect(settings.peers.first?.mode == .dual, "with its mode")
  }

  @Test func theOutputEqualsTheReferenceBuilderForEveryAgent() async throws {
    try plant()
    let master = try MasterFile.parse(MasterFixture.data())
    for name in ["alice", "bob"] {
      let printed = try await document(try run(name))
      let expected = try #require(
        try JSONSerialization.jsonObject(with: try master.viewDocument(for: name))
          as? [String: Any], "the reference is an object")
      #expect(
        NSDictionary(dictionary: printed).isEqual(to: expected),
        "the script and the reference agree for \(name)")
    }
  }

  @Test func aContactIsPrintedAfterTheFamilyAndTheScriptAgreesWithTheReference() async throws {
    let data = ContactsFixture.data(contacts: ["ann"])
    try plant(data, agents: ["alice", "ann"])
    let master = try MasterFile.parse(data)
    for name in ["alice", "ann"] {
      let printed = try await document(try run(name))
      let expected = try #require(
        try JSONSerialization.jsonObject(with: try master.viewDocument(for: name))
          as? [String: Any], "the reference is an object")
      #expect(
        NSDictionary(dictionary: printed).isEqual(to: expected),
        "the script and the reference agree for \(name)")
    }
    let settings = try AgentSettings.parse(Data(try await run("alice").stdout.utf8))
    #expect(settings.peers.map(\.name) == ["bob", "ann"], "the family, then the contact")
    #expect(settings.peers.map(\.family) == ["fam", "other"], "each with its family")
    #expect(settings.peers.last?.role == nil, "a contact is printed without a role")
  }

  @Test func anAgentSeesNoPathOfAPeerThatItDoesNotNeed() async throws {
    try plant()
    let alice = try await run("alice").stdout
    #expect(!alice.contains("pid-bob.token"), "bob's token file is not printed to alice")
    #expect(!alice.contains("BETA.seen"), "bob's cursor is not printed to alice")
    #expect(!alice.contains("/r/state/bob"), "bob's state folder is not printed to alice")
    #expect(alice.contains("pid-alice.token"), "alice's own token file is printed")
    #expect(alice.contains("ALPHA.seen"), "alice's own cursor is printed")
    let ran = try await run("alice")
    let peers = try #require(try document(ran)["peers"] as? [[String: Any]], "peers")
    #expect(
      Set(peers[0].keys) == ["name", "family", "role", "principal_id", "mode"],
      "a peer entry holds exactly what the address book needs")
  }

  @Test func theScriptIsStaticAndHoldsNoValueOfTheMaster() throws {
    let alice = try ViewScript.text(agent: "alice")
    let bob = try ViewScript.text(agent: "bob")
    #expect(
      alice.replacingOccurrences(of: "alice", with: "X")
        == bob.replacingOccurrences(of: "bob", with: "X"),
      "the two scripts differ only in the agent name")
    #expect(!alice.contains("/r/"), "no path of the master is copied into the script")
    #expect(!alice.contains("pid-"), "no principal id of the master is copied into the script")
  }

  @Test(arguments: ["others can write it", "it is a link", "it is a folder"])
  func aMasterThatCannotBeTrustedIsNotRead(fault: String) async throws {
    try plant()
    let master = "\(settingsDir)/agents_settings.json"
    let moved = folder.file("moved.json")
    switch fault {
    case "others can write it":
      try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: master)
    case "it is a link":
      try FileManager.default.moveItem(atPath: master, toPath: moved)
      try FileManager.default.createSymbolicLink(atPath: master, withDestinationPath: moved)
    default:
      try FileManager.default.removeItem(atPath: master)
      try FileManager.default.createDirectory(atPath: master, withIntermediateDirectories: false)
    }

    let output = try await run("alice")

    #expect(output.status != 0, "refused")
    #expect(output.stdout.isEmpty, "nothing is printed: \(output.stdout)")
    #expect(output.stderr.contains("is not a file to trust"), "and why: \(output.stderr)")
  }

  @Test func anUnsafeAgentNameCannotBecomeAScript() {
    #expect(throws: KitFailure.self, "a quote would end the shell string") {
      _ = try ViewScript.text(agent: "o'neil")
    }
  }

  // MARK: - Fail-safe (group 1)

  private func expectNothingPrinted(_ output: Output, _ what: String) {
    #expect(output.status != 0, "\(what): a non-zero exit")
    #expect(output.stdout.isEmpty, "\(what): nothing on stdout, so no wrong mode is ever read")
    #expect(!output.stderr.isEmpty, "\(what): a reason on stderr")
  }

  @Test func aMissingMasterPrintsNothing() async throws {
    try plant()
    try FileManager.default.removeItem(atPath: "\(settingsDir)/agents_settings.json")
    expectNothingPrinted(try await run("alice"), "missing master")
  }

  @Test func anUnreadableMasterPrintsNothing() async throws {
    try plant()
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o000], ofItemAtPath: "\(settingsDir)/agents_settings.json")
    expectNothingPrinted(try await run("alice"), "mode 000")
  }

  @Test func aMasterThatIsNotJSONPrintsNothing() async throws {
    try plant(Data("{bad".utf8))
    expectNothingPrinted(try await run("alice"), "bad JSON")
  }

  @Test func anAgentThatIsNotInTheMasterPrintsNothing() async throws {
    try plant(agents: ["alice", "ghost"])
    expectNothingPrinted(try await run("ghost"), "missing agent")
  }

  private static let breakers: [(String, @Sendable (inout [String: Any]) -> Void)] = [
    ("unknown mode", { MasterFixture.edit(&$0, agent: "alice") { $0["mode"] = "turbo" } }),
    ("mode of the wrong type", { MasterFixture.edit(&$0, agent: "alice") { $0["mode"] = 7 } }),
    (
      "state folder of the wrong type",
      {
        MasterFixture.edit(&$0, agent: "alice") { $0["state_dir"] = 5 }
      }
    ),
    ("version 2", { $0["version"] = 2 }),
    ("agents of the wrong type", { $0["agents"] = ["alice": "x"] }),
    ("unlisted family", { MasterFixture.edit(&$0, agent: "alice") { $0["family"] = "ghost" } }),
    (
      "commline mode without the channel",
      {
        MasterFixture.edit(&$0, agent: "alice") {
          $0["mode"] = "commline"
          $0["commline"] = nil
        }
      }
    ),
    (
      "relative token file",
      {
        MasterFixture.edit(&$0, agent: "alice") {
          var channel = $0["commline"] as? [String: Any] ?? [:]
          channel["token_file"] = "t"
          $0["commline"] = channel
        }
      }
    ),
  ]

  @Test(arguments: breakers.map(\.0))
  func aMasterWithAFaultPrintsNothing(name: String) async throws {
    let fault = try #require(Self.breakers.first { $0.0 == name }, "the fault exists")
    try plant(MasterFixture.data(mutate: fault.1))
    expectNothingPrinted(try await run("alice"), name)
  }

  @Test func aBrokenMasterMakesTheFacadeRouteFileAndKeepTheCachedChannels() async throws {
    try plant()
    let cachePath = folder.file("state/channels.cache.json")
    let good = try await run("alice")
    try FileManager.default.createDirectory(
      atPath: folder.file("state"), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try Data(good.stdout.utf8).write(to: URL(fileURLWithPath: cachePath))
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cachePath)
    try Data("{bad".utf8).write(to: URL(fileURLWithPath: "\(settingsDir)/agents_settings.json"))
    let events = NullEvents()
    let resolver = SettingsResolver(
      script: ScriptSettingsSource(directory: settingsDir, runner: FoundationProcessRunner()),
      cache: JSONFileChannelCache(path: cachePath), events: events)
    let resolution = await resolver.resolve(agent: "alice")
    #expect(resolution.effectiveMode == .file, "routing falls back to file")
    #expect(resolution.source == .cache, "the cached channels are read, so commline mail shows")
    #expect(resolution.settings?.commline != nil, "the commline channel is still configured")
    #expect(resolution.fallbackReason != nil, "the fallback is reported")
  }

  // MARK: - Environment and cost (C3)

  @Test func theScriptRunsInABareEnvironmentFromAnotherFolderAndFast() async throws {
    try plant()
    let output = try await run("bob")
    #expect(output.status == 0, "env -i PATH=/usr/bin:/bin works: \(output.stderr)")
    // A hang guard, not a speed budget: the wall time of a child under a parallel test run says
    // little about its cost, so the measured time is printed below instead.
    #expect(output.seconds < hangGuard, "one call took \(output.seconds) s")
    print("view script call: \(output.seconds) s")
  }
}

private struct NullEvents: EventLog {
  func record(_ event: Event) {}
}
