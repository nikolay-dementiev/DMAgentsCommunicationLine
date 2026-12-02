import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// `AgentCheck` compares the files of an agent with what the current templates produce for it,
/// and changes nothing.
struct AgentCheckTests {
  private static let agentToken = "agent-token-BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"

  /// A service that creates one principal and answers `whoami` for the kind it is told.
  private final class ScriptedService: ServiceConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [WireRequest] = []
    let kind: String
    let failure: WireFailure?
    let unreachable: Bool

    var operations: [String] { lock.withLock { recorded.map(\.operation) } }
    var tokens: [String?] { lock.withLock { recorded.map(\.token) } }

    init(kind: String = "principal", failure: WireFailure? = nil, unreachable: Bool = false) {
      self.kind = kind
      self.failure = failure
      self.unreachable = unreachable
    }

    func exchange(_ request: WireRequest) throws -> WireResponse {
      lock.withLock { recorded.append(request) }
      if unreachable { throw ServiceConnectionError.unreachable("no service") }
      if let failure { return .failure(code: failure.code, message: failure.message) }
      switch request.operation {
      case "principal.create": return .success(.object(["id": .string("p-0001")]))
      case "credential.issue":
        return .success(.object(["token": .string(AgentCheckTests.agentToken)]))
      case "whoami":
        let isAgent = kind == "principal"
        return .success(
          .object([
            "version": .integer(1), "kind": .string(kind),
            "principal_id": isAgent ? .string("p-0001") : .null,
            "family": isAgent ? .string("ops") : .null,
            "role": isAgent ? .string("agent") : .null,
            "name": isAgent ? .string("Alice B") : .null,
          ]))
      default: return .failure(code: .badRequest, message: "unexpected")
      }
    }
  }

  private struct World {
    let home: TemporaryHome
    let layout: HostLayout
    let report: AgentSetupReport

    var instruction: URL { URL(fileURLWithPath: report.instructionFile) }
    var command: URL { URL(fileURLWithPath: report.commandFile ?? "") }

    init() throws {
      home = try TemporaryHome()
      layout = HostLayout(home: home.url)
      try FileManager.default.createDirectory(
        at: layout.storeFolder, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(
        at: layout.supportFolder, withIntermediateDirectories: true)
      try Manifest(
        files: [layout.manifestURL.path], registrations: [], storeFolder: layout.storeFolder.path
      ).write(to: layout.manifestURL)
      report = try AgentSetup(
        layout: layout, storeFolder: layout.storeFolder,
        manifest: FileManifestListing(manifestURL: layout.manifestURL),
        connect: { _ in ScriptedService() }
      ).add(
        AgentRequest(family: "ops", role: "agent", name: "Alice B", client: .claudeCode),
        ownerToken: "owner-token-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
    }

    func check(
      service: ScriptedService = ScriptedService(), client: AgentClient? = .claudeCode
    ) throws -> AgentCheckReport {
      try AgentCheck(layout: layout, storeFolder: layout.storeFolder, connect: { _ in service })
        .check(token: AgentCheckTests.agentToken, client: client)
    }

    /// The bytes, the mode and the modification time of every file under the home, by path.
    func fingerprint() throws -> [String: String] {
      var found: [String: String] = [:]
      let walker = FileManager.default.enumerator(
        at: home.url, includingPropertiesForKeys: nil, options: [])
      while let item = walker?.nextObject() as? URL {
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: item.path, isDirectory: &isFolder)
        if isFolder.boolValue { continue }
        let attributes = try FileManager.default.attributesOfItem(atPath: item.path)
        let stamp = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let mode = (attributes[.posixPermissions] as? Int) ?? 0
        let bytes = (try? Data(contentsOf: item)) ?? Data()
        found[item.path] = "\(stamp) \(mode) \(bytes.base64EncodedString())"
      }
      return found
    }

    func replace(_ file: URL, with text: String) throws {
      try Data(text.utf8).write(to: file)
    }
  }

  // MARK: - The four states

  @Test func test_untouchedFiles_areSame_andAskedOnlyForWhoami() throws {
    let world = try World()
    let service = ScriptedService()

    let report = try world.check(service: service)

    #expect(report.instruction.state == .same, "the instruction file is the template output")
    #expect(report.command?.state == .same, "the command file is the template output")
    #expect(report.allSame, "every checked file is the same")
    #expect(service.operations == ["whoami"], "one request, and it changes nothing")
    #expect(service.tokens == [AgentCheckTests.agentToken], "it is sent with the agent's token")
    #expect(report.instruction.path == world.report.instructionFile, "the instruction path")
    #expect(report.command?.path == world.report.commandFile, "the command path")
    #expect(
      [report.principalID, report.family, report.role, report.name]
        == ["p-0001", "ops", "agent", "Alice B"], "the identity comes from the service")
  }

  @Test func test_oneChangedCharacter_isDiffersAtItsLine() throws {
    let world = try World()
    let original = try String(contentsOf: world.instruction, encoding: .utf8)
    var lines = original.components(separatedBy: "\n")
    lines[2] = String(lines[2].dropLast()) + "?"
    try world.replace(world.instruction, with: lines.joined(separator: "\n"))

    let report = try world.check()

    #expect(report.instruction.state == .differs(line: 3), "the first difference is on line 3")
    #expect(report.command?.state == .same, "the other file is still the same")
    #expect(!report.allSame, "a differing file means not all are the same")
  }

  @Test func test_aFileFromAnOlderTemplate_isDiffers_atTheFirstLineThatDiffers() throws {
    let world = try World()
    let original = try String(contentsOf: world.instruction, encoding: .utf8)
    let lines = original.components(separatedBy: "\n")
    try world.replace(world.instruction, with: lines.dropLast().joined(separator: "\n") + "\n")

    let report = try world.check()

    #expect(
      report.instruction.state == .differs(line: lines.count),
      "a file that lost its last line differs where the template has one more")
  }

  @Test func test_aFileThatIsGone_isMissing() throws {
    let world = try World()
    try FileManager.default.removeItem(at: world.instruction)
    try FileManager.default.removeItem(at: world.command)

    let report = try world.check()

    #expect(report.instruction.state == .missing, "the instruction file is missing")
    #expect(report.command?.state == .missing, "the command file is missing")
    #expect(!report.allSame, "missing is not the same")
  }

  @Test func test_aSymbolicLink_isUnreadable_andNotFollowed() throws {
    let world = try World()
    let elsewhere = world.home.url.appendingPathComponent("elsewhere.md")
    let original = try Data(contentsOf: world.instruction)
    try original.write(to: elsewhere)
    try FileManager.default.removeItem(at: world.instruction)
    try FileManager.default.createSymbolicLink(at: world.instruction, withDestinationURL: elsewhere)

    let report = try world.check()

    guard case .unreadable(let reason) = report.instruction.state else {
      Issue.record("a link is unreadable, not \(report.instruction.state)")
      return
    }
    #expect(reason.contains("symbolic link"), "the reason names the link: \(reason)")
    #expect(try Data(contentsOf: elsewhere) == original, "the target is not touched")
  }

  @Test func test_aFolderInPlaceOfAFile_isUnreadable() throws {
    let world = try World()
    try FileManager.default.removeItem(at: world.command)
    try FileManager.default.createDirectory(at: world.command, withIntermediateDirectories: false)

    let report = try world.check()

    guard case .unreadable(let reason)? = report.command?.state else {
      Issue.record("a folder is unreadable, not \(String(describing: report.command?.state))")
      return
    }
    #expect(reason.contains("not a regular file"), "the reason says so: \(reason)")
  }

  @Test func test_aFileThatCannotBeOpened_isUnreadable_withTheReason() throws {
    let world = try World()
    chmod(world.instruction.path, 0)
    defer { chmod(world.instruction.path, 0o600) }

    let report = try world.check()

    guard case .unreadable(let reason) = report.instruction.state else {
      Issue.record("an unreadable file is unreadable, not \(report.instruction.state)")
      return
    }
    #expect(!reason.isEmpty, "the reason is given")
  }

  // MARK: - Without a client, and the identity

  @Test func test_withoutAClient_theCommandFileIsNotExamined() throws {
    let world = try World()
    try FileManager.default.removeItem(at: world.command)

    let report = try world.check(client: nil)

    #expect(report.command == nil, "no command file is examined")
    #expect(report.allSame, "the instruction file alone decides")
  }

  @Test func test_theFilesText_neverDecidesTheIdentity() throws {
    let world = try World()
    let original = try String(contentsOf: world.instruction, encoding: .utf8)
    try world.replace(
      world.instruction, with: original.replacingOccurrences(of: "Alice B", with: "Mallory"))

    let report = try world.check()

    #expect(report.name == "Alice B", "the name is the service's")
    #expect(report.instruction.state == .differs(line: 1), "the file that names another differs")
  }

  @Test(arguments: ["owner", "observer"])
  func test_aTokenThatIsNotAnAgents_isRefusedAsAgentRequired(kind: String) throws {
    let world = try World()

    do {
      _ = try world.check(service: ScriptedService(kind: kind))
      Issue.record("\(kind) must be refused")
    } catch let error as AgentCheckError {
      guard case .refused(let code, _)? = error.serviceCause else {
        Issue.record("the cause is a refusal: \(error)")
        return
      }
      #expect(code == "agent_required", "the code of \(kind) refusal")
    }
  }

  @Test func test_aRefusalOfTheService_keepsItsCode() throws {
    let world = try World()
    let service = ScriptedService(
      failure: WireFailure(code: .tokenRevoked, message: "the credential was revoked"))

    do {
      _ = try world.check(service: service)
      Issue.record("a refusal must throw")
    } catch let error as AgentCheckError {
      #expect(
        error.serviceCause
          == .refused(code: "token_revoked", message: "the credential was revoked"),
        "the refusal is kept as the service said it")
    }
  }

  @Test func test_aServiceThatIsNotThere_isUnreachable() throws {
    let world = try World()

    do {
      _ = try world.check(service: ScriptedService(unreachable: true))
      Issue.record("no service must throw")
    } catch let error as AgentCheckError {
      #expect(error.serviceCause == .unreachable("no service"), "the cause is unreachable")
    }
  }

  // MARK: - Nothing changes, nothing leaks

  @Test func test_checking_changesNothingOnDisk_inAnyState() throws {
    let world = try World()
    let original = try String(contentsOf: world.instruction, encoding: .utf8)
    try world.replace(world.instruction, with: original + "extra\n")
    try FileManager.default.removeItem(at: world.command)
    let before = try world.fingerprint()

    _ = try world.check()

    #expect(try world.fingerprint() == before, "bytes, modes and times of every file are the same")
    #expect(before.keys.contains { $0.hasSuffix("/manifest.json") }, "the manifest was watched")
  }

  @Test func test_aTokenLikeStringInAChangedLine_neverReachesTheOutput() throws {
    let world = try World()
    let secret = "sk-SECRET-0123456789-DO-NOT-PRINT"
    let original = try String(contentsOf: world.instruction, encoding: .utf8)
    try world.replace(world.instruction, with: original + secret + "\n")
    var lines = original.components(separatedBy: "\n")
    lines[2] = secret
    try world.replace(world.command, with: lines.joined(separator: "\n"))

    let report = try world.check()
    let everything = [
      String(describing: report), String(describing: report.jsonValue),
      report.textLines.joined(separator: "\n"),
    ].joined(separator: "\n")

    #expect(report.instruction.state != .same, "the file differs")
    #expect(!everything.contains("SECRET"), "no content of a file is printed: \(everything)")
    #expect(!everything.contains(AgentCheckTests.agentToken), "the token is not printed either")
  }

  // MARK: - The two forms

  @Test func test_theDocument_andTheText_forEachState() throws {
    let world = try World()
    try FileManager.default.removeItem(at: world.command)
    let report = try world.check()

    guard case .object(let document) = report.jsonValue,
      case .object(let instruction)? = document["instruction"],
      case .object(let command)? = document["command"]
    else {
      Issue.record("the document is an object with both files")
      return
    }

    #expect(document["version"] == .integer(1), "version 1")
    #expect(document["ok"] == .bool(false), "a missing file means not ok")
    #expect(document["principal_id"] == .string("p-0001"), "principal_id")
    #expect(document["family"] == .string("ops"), "family")
    #expect(document["role"] == .string("agent"), "role")
    #expect(document["name"] == .string("Alice B"), "name")
    #expect(instruction["state"] == .string("same"), "instruction state")
    #expect(instruction["first_difference_line"] == .null, "no line for a file that is the same")
    #expect(instruction["reason"] == .null, "no reason for a file that is the same")
    #expect(command["state"] == .string("missing"), "command state")
    #expect(command["path"] == .string(world.report.commandFile ?? ""), "command path")
    #expect(
      report.textLines
        == [
          "instruction: same", "  \(world.report.instructionFile)", "command: missing",
          "  \(world.report.commandFile ?? "")",
        ], "the text: a line per file and its path under it")
  }

  @Test func test_theDocument_ofADifferingAndAnUnreadableFile_carriesTheLineAndTheReason() throws {
    let world = try World()
    let original = try String(contentsOf: world.instruction, encoding: .utf8)
    try world.replace(world.instruction, with: "changed\n" + original)
    try FileManager.default.removeItem(at: world.command)
    try FileManager.default.createDirectory(at: world.command, withIntermediateDirectories: false)

    let report = try world.check()

    guard case .object(let document) = report.jsonValue,
      case .object(let instruction)? = document["instruction"],
      case .object(let command)? = document["command"]
    else {
      Issue.record("the document is an object with both files")
      return
    }
    #expect(instruction["state"] == .string("differs"), "instruction differs")
    #expect(instruction["first_difference_line"] == .integer(1), "on line 1")
    #expect(command["state"] == .string("unreadable"), "command unreadable")
    #expect(command["reason"] != .null, "with a reason")
    #expect(
      report.textLines.contains("  first difference at line 1"),
      "the text names the line: \(report.textLines)")
  }

  @Test func test_withoutAClient_theDocumentHasNoCommand() throws {
    let world = try World()

    let report = try world.check(client: nil)

    guard case .object(let document) = report.jsonValue else {
      Issue.record("an object")
      return
    }
    #expect(document["command"] == .null, "command is null when it was not checked")
    #expect(document["ok"] == .bool(true), "ok when the one file is the same")
    #expect(report.textLines.count == 2, "one file, two lines")
  }

  // MARK: - The page

  private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  /// The field names of the table under the heading, as `a`, `a.b`.
  private func documentedFields() throws -> Set<String> {
    let text = try String(
      contentsOf: Self.root.appendingPathComponent("docs/agents.md"), encoding: .utf8)
    let section = try #require(
      text.components(separatedBy: "### The agent check document").dropFirst().first?
        .components(separatedBy: "\n## ").first, "the section exists")
    return Set(
      section.split(separator: "\n").compactMap { line -> String? in
        guard line.hasPrefix("| `"), let end = line.dropFirst(3).firstIndex(of: "`") else {
          return nil
        }
        return String(line.dropFirst(3)[..<end])
      })
  }

  private func fields(of value: WireValue, prefix: String, into found: inout Set<String>) {
    guard case .object(let object) = value else { return }
    for (key, inner) in object {
      let name = prefix.isEmpty ? key : "\(prefix).\(key)"
      found.insert(name)
      fields(of: inner, prefix: name, into: &found)
    }
  }

  @Test func test_theDocumentAndItsTable_nameTheSameFields_inBothDirections() throws {
    let world = try World()
    var found: Set<String> = []
    fields(of: try world.check().jsonValue, prefix: "", into: &found)
    let documented = try documentedFields()

    #expect(
      found.subtracting(documented).isEmpty,
      "every field of the document is in the table: \(found.subtracting(documented))")
    #expect(
      documented.subtracting(found).isEmpty,
      "every field of the table is in the document: \(documented.subtracting(found))")
  }

  @Test func test_theStatesOfThePage_areTheStatesTheCodeNames() throws {
    let text = try String(
      contentsOf: Self.root.appendingPathComponent("docs/agents.md"), encoding: .utf8)
    let states = ["same", "differs", "missing", "unreadable"]

    for state in states {
      #expect(text.contains("| `\(state)` |"), "the page has a row for the state \(state)")
    }
    #expect(
      Set(
        [
          CheckedFileState.same, .differs(line: 1), .missing, .unreadable("r"),
        ].map(\.name)) == Set(states), "the code names exactly these four")
  }
}
