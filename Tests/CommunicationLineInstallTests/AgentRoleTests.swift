import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// An agent with a role keeps the texts it had; an agent without one gets a sentence without it.
struct AgentRoleTests {
  private static let token = "agent-token-BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"

  private final class Service: ServiceConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [WireRequest] = []
    let role: String?

    var requests: [WireRequest] { lock.withLock { recorded } }

    init(role: String?) { self.role = role }

    func exchange(_ request: WireRequest) throws -> WireResponse {
      lock.withLock { recorded.append(request) }
      switch request.operation {
      case "principal.create": return .success(.object(["id": .string("p-0001")]))
      case "credential.issue":
        return .success(.object(["token": .string(AgentRoleTests.token)]))
      case "whoami":
        return .success(
          .object([
            "version": .integer(1), "kind": .string("principal"),
            "principal_id": .string("p-0001"), "family": .string("ops"),
            "role": role.map(WireValue.string) ?? .null, "name": .string("Alice"),
          ]))
      default: return .failure(code: .badRequest, message: "unexpected")
      }
    }
  }

  private struct World {
    let home: TemporaryHome
    let layout: HostLayout
    let service: Service
    let report: AgentSetupReport

    init(role: String?) throws {
      home = try TemporaryHome()
      layout = HostLayout(home: home.url)
      let service = Service(role: role)
      self.service = service
      try FileManager.default.createDirectory(
        at: layout.storeFolder, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(
        at: layout.supportFolder, withIntermediateDirectories: true)
      try Manifest(
        files: [layout.manifestURL.path], registrations: [], storeFolder: layout.storeFolder.path
      ).write(to: layout.manifestURL)
      report = try AgentSetup(
        layout: layout, storeFolder: layout.storeFolder,
        manifest: FileManifestListing(manifestURL: layout.manifestURL), connect: { _ in service }
      ).add(
        AgentRequest(family: "ops", role: role, name: "Alice", client: .claudeCode),
        ownerToken: "owner-token-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
    }

    func check() throws -> AgentCheckReport {
      try AgentCheck(layout: layout, storeFolder: layout.storeFolder, connect: { _ in service })
        .check(token: AgentRoleTests.token, client: .claudeCode)
    }

    func text(_ path: String?) throws -> String {
      try String(contentsOfFile: path ?? "", encoding: .utf8)
    }
  }

  @Test func test_anAgentWithoutARole_isAddedAndDescribedWithoutOne() throws {
    let world = try World(role: nil)

    let created = world.service.requests.first
    #expect(created?.arguments["role"] == nil, "no role is sent")
    #expect(
      try world.text(world.report.instructionFile)
        .contains("\nYou are Alice, of the family ops (principal id p-0001).\n"),
      "the instruction file")
    #expect(
      try world.text(world.report.commandFile)
        .contains("\nYou are Alice (of ops, principal p-0001) on commline.\n"),
      "the command file")
    #expect(try world.check().allSame, "agent check reads a null role")
  }

  @Test func test_anAgentInstalledWithARole_isStillReportedSame() throws {
    let world = try World(role: "head")
    let invocation =
      "'\(world.layout.clientBinary.path)' --store '\(world.layout.storeFolder.path)' "
      + "--token-file '\(world.report.tokenFile)'"
    // The texts as the release before optional roles wrote them, byte for byte.
    let instructions = """
      # commline: Alice

      You are Alice, a head of the family ops (principal id p-0001).
      Your token is in the file '\(world.report.tokenFile)'. Keep that file private and never copy the
      token anywhere else. Every command below reads it from that file.

      ## Commands

      - List your mail: `\(invocation) inbox`
      - Read a message: `\(invocation) read <message-id>`
      - Send a message: `\(invocation) send --to <principal-id> --subject <text> --body <text>`
      - Acknowledge a message: `\(invocation) acknowledge <message-id>`
      - Wait for mail: `\(invocation) wait --until-mail` (it returns only when mail is waiting)

      ## Rules

      - Reading a message never acknowledges it.
      - Acknowledge it after you have handled it, not before.
      - Mail you have not acknowledged stays in your inbox.
      """
    let command = """
      ---
      description: Handle the commline mail of Alice
      ---

      You are Alice (head of ops, principal p-0001) on commline.

      1. List the inbox: `\(invocation) inbox`
      2. Read each message you will handle: `\(invocation) read <message-id>`
      3. Handle it, then acknowledge it: `\(invocation) acknowledge <message-id>`
         Reading never acknowledges.
      4. Arm the waiter as a background command so that you are woken when mail arrives:
         `\(invocation) wait --until-mail`
         It runs without a time limit and exits only when mail is waiting. Run `inbox` again then.
      """
    try Data(instructions.utf8).write(to: URL(fileURLWithPath: world.report.instructionFile))
    try Data(command.utf8).write(
      to: URL(fileURLWithPath: world.report.commandFile ?? ""))

    #expect(try world.check().allSame, "the files an earlier release wrote")
  }

  @Test(arguments: [nil, "head"])
  func test_theAgentCheckDocument_matchesItsFieldTable(role: String?) throws {
    let world = try World(role: role)
    try Self.compare(
      world.check().jsonValue, page: "agents.md", heading: "### The agent check document")
  }

  @Test(arguments: [nil, "head"])
  func test_theAgentAddDocument_matchesItsFieldTable(role: String?) throws {
    let world = try World(role: role)
    try Self.compare(
      world.report.jsonValue, page: "agents.md", heading: "### The agent add document")
  }

  // MARK: - The field tables

  private static func compare(_ document: WireValue, page: String, heading: String) throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let text = try String(contentsOf: root.appendingPathComponent("docs/\(page)"), encoding: .utf8)
    var listed: [String: Set<String>] = [:]
    let section = text.components(separatedBy: heading + "\n").dropFirst().first ?? ""
    for line in (section.components(separatedBy: "\n#").first ?? "").split(separator: "\n")
    where line.hasPrefix("| `") {
      let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
      listed[cells[0].trimmingCharacters(in: CharacterSet(charactersIn: "`"))] = Set(
        cells[1].components(separatedBy: " or "))
    }
    var produced: [String: String] = [:]
    func walk(_ value: WireValue, _ path: String) {
      guard case .object(let fields) = value else { return }
      for (name, field) in fields {
        let child = path.isEmpty ? name : path + "." + name
        switch field {
        case .null: produced[child] = "null"
        case .bool: produced[child] = "boolean"
        case .integer: produced[child] = "integer"
        case .string: produced[child] = "string"
        case .array: produced[child] = "array"
        case .object: produced[child] = "object"
        }
        walk(field, child)
      }
    }
    walk(document, "")

    #expect(!listed.isEmpty, "\(page) has a table under \(heading)")
    #expect(Set(produced.keys) == Set(listed.keys), "the same fields: \(produced.keys.sorted())")
    for (name, type) in produced {
      #expect(listed[name]?.contains(type) == true, "\(name) is \(type)")
    }
    #expect(listed["role"] == ["string", "null"], "the role is a string or null")
  }
}
