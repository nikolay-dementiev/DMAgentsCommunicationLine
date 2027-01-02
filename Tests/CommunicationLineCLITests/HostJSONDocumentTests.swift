import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// The documents of the four host commands, built by the real host commands on a temporary home
/// with a recording launchd and a scripted service. Nothing reaches the real launchd or the home
/// of the account that runs the test.
struct HostJSONDocumentTests {
  private static let agentToken = "agent-token-BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"
  private static let ownerToken = "owner-token-0123456789-abcdefghijklmnopqrstuvwxyz"

  private final class World {
    let root = "/tmp/clj-" + UUID().uuidString.prefix(8).lowercased()
    let launchd = CountingLaunchd()
    let layout: HostLayout
    private let host: SystemHostCommands
    private(set) var output = ""
    private(set) var errors = ""

    let home: String

    init(homeName: String = "home") throws {
      home = root + "/" + homeName
      let programs = URL(fileURLWithPath: root + "/programs", isDirectory: true)
      try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
      for name in [
        HostLayout.clientName, HostLayout.serviceName, HostLayout.starterName,
        HostLayout.agentEntryName,
      ]
        + MailLayout.programNames
      {
        try Data(name.utf8).write(to: programs.appendingPathComponent(name))
      }
      try FileManager.default.createDirectory(
        atPath: home, withIntermediateDirectories: true)
      layout = HostLayout(home: URL(fileURLWithPath: home, isDirectory: true))
      host = SystemHostCommands(
        executableFolder: programs, userID: 501, defaultHome: layout.home, launchd: launchd,
        readiness: Ready(),
        connect: { _ in
          Service { request in
            switch request.operation {
            case "owner.credential": return .success(.object(["token": .string(ownerToken)]))
            case "principal.create": return .success(.object(["id": .string("p-0001")]))
            case "credential.issue": return .success(.object(["token": .string(agentToken)]))
            default: return .success()
            }
          }
        })
    }

    deinit { try? FileManager.default.removeItem(atPath: root) }

    /// Runs one command line and returns the status; the output is read from `output`.
    func run(_ arguments: [String]) -> Int32 {
      output = ""
      errors = ""
      let token = root + "/owner-for-agents.token"
      FileManager.default.createFile(
        atPath: token, contents: Data((HostJSONDocumentTests.ownerToken + "\n").utf8),
        attributes: [.posixPermissions: 0o600])
      let withToken =
        arguments.first == "agent"
        ? arguments + ["--token-file", token, "--store", layout.storeFolder.path] : arguments
      return CommandRunner(
        connect: { _ in FakeConnection() },
        tokenReader: TokenReader(standardInput: { nil }, userID: UInt32(geteuid())),
        standardOutput: { self.output += $0 + "\n" }, standardError: { self.errors += $0 + "\n" },
        host: host
      ).run(withToken + ["--home", home])
    }

    /// The same command as the installed `commline` runs it: from the folder it was placed in.
    func runInstalled(_ arguments: [String]) -> Int32 {
      output = ""
      errors = ""
      let installed = SystemHostCommands(
        executableFolder: layout.binFolder, userID: 501, defaultHome: layout.home,
        launchd: launchd, readiness: Ready(), connect: { _ in Service { _ in .success() } })
      return CommandRunner(
        connect: { _ in FakeConnection() },
        tokenReader: TokenReader(standardInput: { nil }, userID: UInt32(geteuid())),
        standardOutput: { self.output += $0 + "\n" }, standardError: { self.errors += $0 + "\n" },
        host: installed
      ).run(arguments + ["--home", home])
    }

    func document() throws -> [String: Any] {
      let line = output.trimmingCharacters(in: .newlines)
      #expect(!line.contains("\n"), "exactly one line: \(output)")
      return try #require(
        try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
        "a JSON object: \(output)")
    }
  }

  private struct Ready: ServiceReadiness {
    func waitUntilAnswering(socket: URL, within seconds: TimeInterval) throws {}
  }

  private final class Service: ServiceConnection, @unchecked Sendable {
    let answer: @Sendable (WireRequest) -> WireResponse
    init(_ answer: @escaping @Sendable (WireRequest) -> WireResponse) { self.answer = answer }
    func exchange(_ request: WireRequest) throws -> WireResponse { answer(request) }
  }

  @Test func test_install_json_isTheDocumentOfTheInstall() throws {
    let world = try World()

    let status = world.run(["install", "--json"])

    #expect(status == 0, "the install finished: \(world.errors)")
    let document = try world.document()
    #expect(
      Set(document.keys) == (try JSONConventionPageTests.documentedFields(of: "install")),
      "exactly the fields of the page: \(document.keys.sorted())")
    #expect(document["version"] as? Int == 1, "version 1")
    #expect(document["upgraded"] as? Bool == false, "a first install is not an upgrade")
    #expect(document["home"] as? String == world.home, "the home")
    #expect(document["programs"] as? String == world.layout.binFolder.path, "the programs folder")
    #expect(document["store"] as? String == world.layout.storeFolder.path, "the store folder")
    #expect(document["socket"] as? String == world.layout.socketURL.path, "the socket")
    #expect(
      document["owner_token_file"] as? String == world.layout.ownerTokenURL.path, "the token file")
    #expect(document["owner_token_issued"] as? Bool == true, "a token was issued")
    #expect(!world.output.contains(Self.ownerToken), "the token itself is never printed")
  }

  @Test func test_install_json_aSecondRun_isAnUpgradeThatKeepsTheTokenFile() throws {
    let world = try World()
    _ = world.run(["install"])

    let status = world.run(["install", "--json"])

    #expect(status == 0, "the upgrade finished: \(world.errors)")
    let document = try world.document()
    #expect(document["upgraded"] as? Bool == true, "an upgrade")
    #expect(document["owner_token_issued"] as? Bool == false, "the token file was kept")
  }

  @Test func test_install_json_namesTheMailProgramsAndNoRollback() throws {
    let world = try World()

    _ = world.run(["install", "--json"])

    let document = try world.document()
    let mail = MailLayout(home: URL(fileURLWithPath: world.home))
    #expect(document["mail_only"] as? Bool == false, "the whole install")
    #expect(document["mail_programs"] as? String == mail.binFolder.path, "where they are")
    #expect(document["mail_rollback"] is NSNull, "nothing was taken over")
  }

  @Test func test_install_mailOnly_json_hasNullWhereThereIsNoService() throws {
    let world = try World()

    let status = world.run(["install", "--mail-only", "--json"])

    #expect(status == 0, "the mail programs were placed: \(world.errors)")
    let document = try world.document()
    #expect(
      Set(document.keys) == (try JSONConventionPageTests.documentedFields(of: "install")),
      "the same fields: \(document.keys.sorted())")
    #expect(document["mail_only"] as? Bool == true, "only the mail programs")
    for key in ["programs", "store", "socket", "owner_token_file", "owner_token_issued"] {
      #expect(document[key] is NSNull, "\(key) is null")
    }
  }

  @Test func test_install_mailOnly_text_saysWhereTheProgramsAre() throws {
    let world = try World()

    let status = world.run(["install", "--mail-only"])

    let mail = MailLayout(home: URL(fileURLWithPath: world.home))
    #expect(status == 0, "placed: \(world.errors)")
    #expect(
      world.output
        == "installed\nmail programs: \(mail.binFolder.path)\n"
        + "notification program not installed, so mail-wake can"
        + " show nothing: commline-notifier is not beside commline\n"
        + "to start mail-wake, run: commline mail-wake enable --home \(world.home)\n",
      "the programs and the line that says how to start mail-wake")
  }

  @Test func test_install_byTheInstalledCommline_saysTheMailProgramsWereLeft() throws {
    let world = try World()
    _ = world.run(["install"])

    _ = world.runInstalled(["install"])

    #expect(
      world.output.contains("mail programs: left as they are"),
      "it is said: \(world.output) \(world.errors)")
  }

  @Test func test_install_text_isUnchanged() throws {
    let world = try World()

    let status = world.run(["install"])

    #expect(status == 0, "the install finished: \(world.errors)")
    #expect(
      world.output
        == """
        installed
        programs: \(world.layout.binFolder.path)
        store: \(world.layout.storeFolder.path)
        owner token file: \(world.layout.ownerTokenURL.path)
        mail programs: \(MailLayout(home: URL(fileURLWithPath: world.home)).binFolder.path)
        notification program not installed, so mail-wake can show nothing: \
        commline-notifier is not beside commline
        to start mail-wake, run: commline mail-wake enable --home \(world.home)

        """, "the text lines as before, and how to start mail-wake")
  }

  @Test func test_install_aHomeWithASpace_isQuotedInTheCommandToRunNext() throws {
    let world = try World(homeName: "my home")

    let status = world.run(["install"])

    #expect(status == 0, "the install finished: \(world.errors)")
    #expect(
      world.output.contains("commline mail-wake enable --home '\(world.home)'\n"),
      "one argument for a shell: \(world.output)")
  }

  @Test func test_install_thatFails_namesItsHomeInTheCommandToRunAgain() throws {
    let world = try World(homeName: "my home")
    world.launchd.refuseBootstrap()

    let status = world.run(["install"])

    #expect(status != 0, "launchd refused")
    #expect(
      world.errors.contains("run commline install --home '\(world.home)' again"),
      "the same home: \(world.errors)")
  }

  @Test func test_uninstall_json_listsWhatWasRemoved() throws {
    let world = try World()
    _ = world.run(["install"])

    let status = world.run(["uninstall", "--json"])

    #expect(status == 0, "the uninstall finished: \(world.errors)")
    let document = try world.document()
    #expect(
      Set(document.keys) == (try JSONConventionPageTests.documentedFields(of: "uninstall")),
      "exactly the fields of the page: \(document.keys.sorted())")
    #expect(document["store_deleted"] as? Bool == false, "the store stays")
    #expect(document["store"] as? String == world.layout.storeFolder.path, "the store folder")
    let removed = document["removed"] as? [String] ?? []
    #expect(removed.contains(world.layout.clientBinary.path), "the program is listed: \(removed)")
    #expect(removed.last == world.layout.manifestURL.path, "the manifest goes last: \(removed)")
  }

  @Test func test_uninstall_text_isUnchanged() throws {
    let world = try World()
    _ = world.run(["install"])

    _ = world.run(["uninstall"])

    #expect(
      world.output == "uninstalled\nstore kept: \(world.layout.storeFolder.path)\n"
        + "remove the client hook entries that name mail-hook\n",
      "the text lines as before")
  }

  @Test func test_ownerRecover_json_namesTheTokenFile_notTheToken() throws {
    let world = try World()
    _ = world.run(["install"])

    let status = world.run(["owner", "recover", "--json"])

    #expect(status == 0, "the recovery finished: \(world.errors)")
    let document = try world.document()
    #expect(
      Set(document.keys) == (try JSONConventionPageTests.documentedFields(of: "owner recover")),
      "exactly the fields of the page: \(document.keys.sorted())")
    #expect(
      document["owner_token_file"] as? String == world.layout.ownerTokenURL.path, "the file")
    let token = try String(contentsOf: world.layout.ownerTokenURL, encoding: .utf8)
      .trimmingCharacters(in: .newlines)
    #expect(!world.output.contains(token), "the token itself is never printed")
  }

  @Test func test_agentAdd_json_usesTheFieldsOfAnAgentOfTheMigrationReport() throws {
    let world = try World()
    _ = world.run(["install"])

    let status = world.run([
      "agent", "add", "--family", "ops", "--role", "head", "--name", "alice", "--client",
      "claude-code", "--json",
    ])

    #expect(status == 0, "the agent was added: \(world.errors)")
    let document = try world.document()
    #expect(
      Set(document.keys) == (try JSONConventionPageTests.documentedFields(of: "agent add")),
      "exactly the fields of the page: \(document.keys.sorted())")
    #expect(document["principal_id"] as? String == "p-0001", "the principal")
    #expect(document["family"] as? String == "ops", "the family")
    #expect(document["name"] as? String == "alice", "the name")
    #expect(document["role"] as? String == "head", "the role")
    let tokenFile = document["token_file"] as? String ?? ""
    #expect(
      tokenFile == world.layout.storeFolder.path + "/agents/p-0001.token", "the token file path")
    #expect((document["command_file"] as? String)?.hasSuffix("commline-alice.md") == true, "client")
    #expect(!world.output.contains(Self.agentToken), "the token itself is never printed")
    #expect(!world.output.contains(Self.ownerToken), "the owner token is never printed")
  }

  @Test func test_agentAdd_json_withoutAClient_hasANullCommandFile() throws {
    let world = try World()
    _ = world.run(["install"])

    _ = world.run([
      "agent", "add", "--family", "ops", "--role", "agent", "--name", "bob", "--json",
    ])

    let document = try world.document()
    #expect(document["command_file"] is NSNull, "no client, no command file: \(document)")
  }

  @Test func test_agentAdd_text_isUnchanged() throws {
    let world = try World()
    _ = world.run(["install"])

    _ = world.run(["agent", "add", "--family", "ops", "--role", "agent", "--name", "bob"])

    let store = world.layout.storeFolder.path
    #expect(
      world.output
        == """
        agent: p-0001
        token file: \(store)/agents/p-0001.token
        instructions: \(store)/agents/p-0001.md

        """, "the text lines as before")
  }
}
