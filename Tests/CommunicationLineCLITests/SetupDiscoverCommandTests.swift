import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

struct SetupDiscoverCommandTests {
  private static func runner(
    _ host: any HostCommands, output: @escaping (String) -> Void,
    errors: @escaping (String) -> Void = { _ in }
  ) -> CommandRunner {
    CommandRunner(
      connect: { _ in FakeConnection() }, tokenReader: TokenReader(standardInput: { nil }),
      standardOutput: output, standardError: errors, host: host)
  }

  @Test func test_theOptionsReachTheHost() {
    let host = FakeHost(result: .success(["{}"]))

    let status = Self.runner(host, output: { _ in }).run([
      "setup", "discover", "--projects", "/tmp/a", "--projects", "/tmp/b", "--mailbox", "/tmp/m.md",
      "--json",
    ])

    #expect(status == 0, "found things are not a failure")
    #expect(
      host.discoveries == [
        FakeHost.DiscoverCall(
          home: nil, projects: ["/tmp/a", "/tmp/b"], mailboxes: ["/tmp/m.md"], asJSON: true)
      ], "every named folder and file")
  }

  @Test(arguments: ["--projects", "--mailbox"])
  func test_aRelativePath_isAUsageError(option: String) {
    let host = FakeHost()
    var errors = ""

    let status = Self.runner(host, output: { _ in }, errors: { errors += $0 }).run([
      "setup", "discover", option, "here",
    ])

    #expect(status == 2, "\(option) here would depend on the current folder")
    #expect(errors.contains("\(option) must be an absolute path"), "says which: \(errors)")
    #expect(host.discoveries.isEmpty, "nothing is looked at")
  }

  @Test func test_discover_reportsTheGivenHomeAndChangesNothing() throws {
    let world = try HostWorld()
    let claude = world.home + "/.claude"
    try FileManager.default.createDirectory(atPath: claude, withIntermediateDirectories: true)
    try Data("rules".utf8).write(to: URL(fileURLWithPath: claude + "/CLAUDE.md"))
    let before = try FileManager.default.subpathsOfDirectory(atPath: world.root).sorted()

    let status = world.run(["setup", "discover", "--home", world.home, "--json"])

    #expect(status == 0, "errors: \(world.errors)")
    #expect(world.output.contains(claude + "/CLAUDE.md"), "the file of the given home")
    #expect(world.output.contains(#""version":1"#), "the document")
    #expect(
      try FileManager.default.subpathsOfDirectory(atPath: world.root).sorted() == before,
      "nothing was created or removed")
    #expect(world.launchd.calls == ["print"], "launchd was only asked")
  }

  @Test func test_withoutJSON_itSaysTheSameInShort() throws {
    let world = try HostWorld()

    let status = world.run(["setup", "discover", "--home", world.home])

    #expect(status == 0, "errors: \(world.errors)")
    for line in ["commline: absent", "mail kit: absent", "channel: commline", "--json"] {
      #expect(world.output.contains(line), "\(line) in \(world.output)")
    }
  }

  @Test(arguments: [(nil as String?, "unknown"), ("given", "not_found")])
  func test_aMoverVariable_countsOnlyForTheCallersOwnHome(
    home: String?, state: String
  ) throws {
    let world = try HostWorld()
    let host = SystemHostCommands(
      executableFolder: URL(fileURLWithPath: world.root), userID: 501,
      defaultHome: URL(fileURLWithPath: world.home, isDirectory: true), launchd: world.launchd,
      environment: ["CODEX_HOME": "/tmp/elsewhere"])

    let document = try host.discover(
      home: home.map { _ in world.home }, projects: [], mailboxes: [], asJSON: true
    ).joined()

    #expect(document.contains(#""id":"codex","state":""# + state), "\(document)")
  }
}

struct SetupDiscoverOutputTests {
  @Test func test_theJSONLine_holdsNoControlOrDirectionCharacter() throws {
    let world = try HostWorld()
    let project = world.root + "/project\u{9B}\u{202E}"
    try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: URL(fileURLWithPath: project + "/CLAUDE.md"))

    let status = world.run(
      ["setup", "discover", "--home", world.home, "--projects", project, "--json"])

    #expect(status == 0, "errors: \(world.errors)")
    let raw = world.output.unicodeScalars.filter { $0.value == 0x9B || $0.value == 0x202E }
    #expect(raw.isEmpty, "a stranger's file name cannot steer the terminal")
    #expect(world.output.contains(#"\u009B\u202E"#), "the value is escaped, not dropped")
  }
}
