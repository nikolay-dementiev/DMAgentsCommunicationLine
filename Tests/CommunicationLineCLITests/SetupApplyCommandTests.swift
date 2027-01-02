import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import CryptoKit
import Foundation
import Testing

final class Box<Value>: @unchecked Sendable {
  var value: Value
  init(_ value: Value) { self.value = value }
}

/// Stands for `mail-settings apply`: makes the files the plan copy lists for its steps. The two
/// families share no code, so what the real tool writes is proven by its own tests.
private func mailSettings(_ calls: Box<[[String]]>) -> MailHook.Run {
  { path, arguments, _ in
    calls.value.append([path] + arguments)
    let data = try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
    guard sha256(data) == arguments[4] else { return 3 }
    let plan = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    let steps = plan?["steps"] as? [[String: Any]] ?? []
    for step in steps where step["program"] as? String == "mail-settings" {
      for write in step["writes"] as? [[String: String]] ?? [] {
        let file = URL(fileURLWithPath: write["path"] ?? "")
        try FileManager.default.createDirectory(
          at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((step["arguments"] as? [String] ?? []).description.utf8).write(to: file)
      }
    }
    return 0
  }
}

private func sha256(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// A temporary folder with a home in it, and the real host commands on that home.
final class ApplyWorld {
  let root = "/tmp/cla-" + UUID().uuidString.prefix(8).lowercased()
  let asked = Box<[String]>([])
  let tools = Box<[[String]]>([])
  private(set) var output = ""
  private(set) var errors = ""
  private var host: (any HostCommands)?
  private let service: FakeConnection

  var home: String { root + "/fixture-home" }

  init(answer: String = "y", terminal: Bool = true, running: Bool = false) throws {
    let programs = URL(fileURLWithPath: root + "/programs", isDirectory: true)
    for folder in [programs.path, root + "/fixture-home"] {
      try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }
    for name in [
      HostLayout.clientName, HostLayout.serviceName, HostLayout.starterName,
      HostLayout.agentEntryName,
    ]
      + MailLayout.programNames
    {
      try Data(name.utf8).write(to: programs.appendingPathComponent(name))
    }
    let made = Box<[WireValue]>([])
    let service = FakeConnection { request in
      switch request.operation {
      case "principal.create":
        let id = WireValue.string("p\(made.value.count + 1)")
        made.value.append(
          .object([
            "id": id, "family": request.arguments["family"] ?? .null,
            "name": request.arguments["name"] ?? .null, "enabled": .bool(true),
          ]))
        return .success(.object(["id": id]))
      case "credential.issue": return .success(.object(["token": .string("agent-credential")]))
      case "principal.list": return .success(.object(["principals": .array(made.value)]))
      case "grant.list": return .success(.object(["grants": .array([])]))
      case "rule.list": return .success(.object(["rules": .array([])]))
      default: return .success()
      }
    }
    self.service = service
    let launchd = CountingLaunchd()
    if running { try Self.install(into: URL(fileURLWithPath: root + "/fixture-home"), launchd) }
    let asked = asked
    host = SystemHostCommands(
      executableFolder: programs, userID: 501,
      defaultHome: URL(fileURLWithPath: root + "/fixture-home", isDirectory: true),
      launchd: launchd, connect: { _ in service }, hasTerminal: { terminal },
      askPerson: {
        asked.value.append($0)
        return answer
      }, runTool: mailSettings(tools))
  }

  /// The files of an install whose service runs, without running one.
  private static func install(into home: URL, _ launchd: CountingLaunchd) throws {
    let layout = HostLayout(home: home.standardizedFileURL)
    let mail = MailLayout(home: home.standardizedFileURL)
    let files: [(URL, String, Int)] = [
      (
        layout.manifestURL,
        #"{"version":1,"files":[],"folders":[],"registrations":[],"storeFolder":""}"#, 0o600
      ),
      (layout.clientBinary, "", 0o700), (layout.ownerTokenURL, "owner-credential\n", 0o600),
      (mail.manifestURL, "installed", 0o600),
      (mail.binFolder.appendingPathComponent("mail-settings"), "", 0o700),
    ]
    for (url, text, mode) in files {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try Data(text.utf8).write(to: url)
      try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }
    launchd.holds(
      LoadedJob(plistPath: layout.plistURL.path, programPath: layout.serviceBinary.path))
  }

  var requests: [String] { service.requests.map(\.operation) }

  deinit { try? FileManager.default.removeItem(atPath: root) }

  func run(_ arguments: [String]) throws -> Int32 {
    let host = try #require(host, "the host")
    return CommandRunner(
      connect: { _ in FakeConnection() }, tokenReader: TokenReader(standardInput: { nil }),
      standardOutput: { self.output += $0 + "\n" }, standardError: { self.errors += $0 + "\n" },
      host: host
    ).run(arguments)
  }

  /// Every file under the folder with its content.
  func files() throws -> [String: Data] {
    var found: [String: Data] = [:]
    for name in try FileManager.default.subpathsOfDirectory(atPath: root) {
      var isFolder: ObjCBool = false
      let path = root + "/" + name
      FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
      if !isFolder.boolValue {
        found[path] = try Data(contentsOf: URL(fileURLWithPath: path))
      }
    }
    return found
  }

  func plan(
    home other: String? = nil, commline: Bool = false, instructionFile: String? = nil
  ) throws -> [String: Any] {
    let channel =
      commline
      ? #""commline","reads":[{"reader":"reader","agent":"writer"}]"#
      : #""file","mailbox_folder":""# + root + #"/boxes""#
    let file = instructionFile.map { #","instruction_file":""# + $0 + #"""# } ?? ""
    let answers =
      #"{"version":1,"channel":"# + channel + #","groups":["#
      + #"{"name":"demo","agents":[{"name":"writer","client":"claude-code","folder":"/tmp/p""#
      + file
      + #"},{"name":"reader","client":"claude-code","folder":"/tmp/p"}]}]}"#
    try Data(answers.utf8).write(to: URL(fileURLWithPath: root + "/answers.json"))
    let status = try run(
      [
        "setup", "plan", "--answers", root + "/answers.json", "--out", root + "/plan.json",
      ] + (other.map { ["--home", $0] } ?? [])
        + (commline
          ? ["--token-file", home + "/Library/Application Support/commline/store/owner.token"] : [])
    )
    #expect(status == 0, "a plan: \(errors)")
    let data = try Data(contentsOf: URL(fileURLWithPath: root + "/plan.json"))
    return try #require(
      try JSONSerialization.jsonObject(with: data) as? [String: Any], "the document")
  }

  func apply(_ extra: [String] = []) throws -> Int32 {
    try run(["setup", "apply", "--plan", root + "/plan.json"] + extra)
  }
}

struct SetupApplyCommandTests {
  @Test func test_aFullRun_changesOnlyWhatThePlanLists() throws {
    let world = try ApplyWorld()
    let plan = try world.plan()
    let before = try world.files()

    let status = try world.apply()

    #expect(status == 0, "applied: \(world.errors)")
    let steps = try #require(plan["steps"] as? [[String: Any]], "steps")
    let writes = steps.flatMap { $0["writes"] as? [[String: String]] ?? [] }.compactMap {
      $0["path"]
    }
    let folders =
      steps.flatMap { $0["creates_in"] as? [String] ?? [] }
      + [world.home + "/Library/Application Support/commline/setup"]
    let after = try world.files()
    let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
    let unlisted = changed.filter { path in
      !writes.contains(path) && !folders.contains { path.hasPrefix($0 + "/") }
    }
    #expect(unlisted.isEmpty, "not shown to the person: \(unlisted.sorted())")
    #expect(writes.allSatisfy { after[$0] != nil }, "everything listed is there")
    #expect(world.asked.value.count == 1, "one question from commline")
    let call = try #require(world.tools.value.first, "the mail tool was run")
    let tool = world.home + "/Library/Application Support/agent-mail/bin/mail-settings"
    #expect(call[0] == tool, "the installed one")
    #expect(
      try Data(contentsOf: URL(fileURLWithPath: call[3]))
        == Data(contentsOf: URL(fileURLWithPath: world.root + "/plan.json")),
      "it reads the bytes that were approved")
    #expect(world.output.contains("applied"), "\(world.output)")
  }

  @Test func test_aPlanForCommline_runsAsTheOwnerAndChangesOnlyWhatItLists() throws {
    let world = try ApplyWorld(running: true)
    let plan = try world.plan(commline: true)
    let before = try world.files()

    let status = try world.apply()

    #expect(status == 0, "applied: \(world.errors)")
    let steps = try #require(plan["steps"] as? [[String: Any]], "steps")
    let writes = steps.flatMap { $0["writes"] as? [[String: String]] ?? [] }.compactMap {
      $0["path"]
    }
    let folders =
      steps.flatMap { $0["creates_in"] as? [String] ?? [] }
      + [world.home + "/Library/Application Support/commline/setup"]
    let after = try world.files()
    let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
    let unlisted = changed.filter { path in
      !writes.contains(path) && !folders.contains { path.hasPrefix($0 + "/") }
    }
    #expect(unlisted.isEmpty, "not shown to the person: \(unlisted.sorted())")
    #expect(world.requests.filter { $0 == "grant.add" }.count == 1, "\(world.requests)")
    let call = try #require(world.tools.value.first, "the mail tool was run")
    #expect(
      call.suffix(4) == ["--bind", "writer=p1", "--bind", "reader=p2"], "bound: \(call)")
    let written = after.values.map { String(decoding: $0, as: UTF8.self) }
    #expect(
      written.filter { $0.contains("owner-credential") }.count == 1, "the token stays in its file")
  }

  @Test func test_anotherHomeThanTheAccounts_isNamedOnTheScreen() throws {
    let world = try ApplyWorld(answer: "n")
    _ = try world.plan(home: world.root + "/other-home")

    _ = try world.apply(["--home", world.root + "/other-home"])

    let screen = try #require(world.asked.value.first, "the screen")
    #expect(
      screen.contains("This works in \(world.root)/other-home, not in your home folder."),
      "named: \(screen)")
    #expect(!screen.contains("~/"), "and no path looks like one of the account")
  }

  @Test func test_aSecondRun_saysItIsDone() throws {
    let world = try ApplyWorld()
    _ = try world.plan()
    _ = try world.apply()
    let after = try world.files()

    #expect(try world.apply(["--json"]) == 0, "\(world.errors)")
    #expect(world.output.contains(#""result":"already_applied""#), "\(world.output)")
    #expect(try world.files() == after, "nothing written")
  }

  @Test(arguments: [("n", true, "declined"), ("y", false, "no_terminal")])
  func test_withoutAYes_itExits15AndTheFolderIsAsBefore(
    answer: String, terminal: Bool, reason: String
  ) throws {
    let world = try ApplyWorld(answer: answer, terminal: terminal)
    _ = try world.plan()
    let before = try world.files()

    let status = try world.apply(["--json"])

    #expect(status == 15, "refused: \(world.errors)")
    #expect(world.errors.contains(#""code":"apply_refused""#), "\(world.errors)")
    #expect(world.errors.contains(#""reason":""# + reason), "\(world.errors)")
    #expect(try world.files() == before, "nothing changed")
  }

  @Test func test_aFileThatIsNoPlan_exits13() throws {
    let world = try ApplyWorld()
    try Data("{}".utf8).write(to: URL(fileURLWithPath: world.root + "/plan.json"))

    #expect(try world.apply(["--json"]) == 13, "\(world.errors)")
    #expect(world.errors.contains(#""reason":"plan_invalid""#), "\(world.errors)")
  }
}

struct ForegroundProgramTests {
  @Test func test_theStatusOfTheProgramIsReturned() throws {
    #expect(try ForegroundProgram.run("/bin/sh", ["-c", "exit 3"]) == 3, "its exit status")
    #expect(try ForegroundProgram.run("/bin/sh", ["-c", "kill -9 $$"]) == 137, "ended by a signal")
  }

  @Test func test_aProgramThatIsNotThere_isAFailure() {
    #expect(throws: (any Error).self) { try ForegroundProgram.run("/nonexistent/tool", []) }
  }
}
