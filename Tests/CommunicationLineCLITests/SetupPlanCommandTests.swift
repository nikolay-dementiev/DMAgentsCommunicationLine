import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

private func answers(_ extra: String = "") -> String {
  #"{"version":1,"channel":"commline","groups":[{"name":"demo","agents":["#
    + #"{"name":"writer","client":"claude-code","folder":"/tmp/p"}]}]"# + extra + "}"
}

/// Runs `setup plan` on the world's home with the given answers.
private func plan(
  _ world: HostWorld, _ text: String = answers(), extra: [String] = []
) throws -> Int32 {
  try Data(text.utf8).write(to: URL(fileURLWithPath: world.root + "/answers.json"))
  return world.run(
    [
      "setup", "plan", "--answers", world.root + "/answers.json", "--out",
      world.root + "/plan.json",
      "--home", world.home,
    ] + extra)
}

struct SetupPlanCommandTests {
  @Test func test_theOptionsReachTheHost() {
    let host = FakeHost(result: .success(["{}"]))
    let runner = CommandRunner(
      connect: { _ in FakeConnection() }, tokenReader: TokenReader(standardInput: { nil }),
      standardOutput: { _ in }, standardError: { _ in }, host: host)

    let status = runner.run(["setup", "plan", "--answers", "/a.json", "--out", "/p.json", "--json"])

    #expect(status == 0, "a plan")
    #expect(
      host.plans == [
        FakeHost.PlanCall(home: nil, answersFile: "/a.json", planFile: "/p.json", asJSON: true)
      ], "both files")
  }

  @Test(arguments: [
    ["setup", "plan", "--out", "/p.json"], ["setup", "plan", "--answers", "/a.json"],
    ["setup", "plan", "--answers", "a.json", "--out", "/p.json"],
    ["setup", "plan", "--answers", "/a.json", "--out", "p.json"],
  ])
  func test_bothFiles_areNeededAsAbsolutePaths(arguments: [String]) throws {
    let world = try HostWorld()

    #expect(world.run(arguments) == 2, "\(arguments)")
    #expect(world.host.calls.isEmpty, "nothing is looked at")
  }

  @Test func test_aPlan_isWrittenPrivatelyAndSaysWhatToRun() throws {
    let world = try HostWorld()

    let status = try plan(world)

    #expect(status == 0, "errors: \(world.errors)")
    let file = world.root + "/plan.json"
    let written = try String(contentsOfFile: file, encoding: .utf8)
    #expect(written.contains(#""plan_sha256""#), "the document")
    let mode = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int
    #expect(mode == 0o600, "only for the person")
    #expect(world.output.contains("commline setup apply --plan " + file), "the one command")
    #expect(world.output.contains("nobody"), "and that no new right is given")
    #expect(
      try FileManager.default.subpathsOfDirectory(atPath: world.home).isEmpty,
      "the home is untouched")
  }

  @Test func test_aPlanFileThatIsThere_isNotReplaced() throws {
    let world = try HostWorld()
    try Data("mine".utf8).write(to: URL(fileURLWithPath: world.root + "/plan.json"))

    let status = try plan(world)

    #expect(status == 14, "errors: \(world.errors)")
    #expect(world.errors.contains("plan_file_exists"), "says which check: \(world.errors)")
    #expect(
      try String(contentsOfFile: world.root + "/plan.json", encoding: .utf8) == "mine", "kept")
  }

  @Test func test_refusedAnswers_exit13AndNameTheField() throws {
    let world = try HostWorld()

    let status = try plan(world, answers(#","surprise":1"#), extra: ["--json"])

    #expect(status == 13, "errors: \(world.errors)")
    for part in [
      #""code":"answers_refused""#, #""reason":"unknown_field""#, #""field":"surprise""#,
    ] {
      #expect(world.errors.contains(part), "\(part) in \(world.errors)")
    }
    #expect(!FileManager.default.fileExists(atPath: world.root + "/plan.json"), "nothing written")
  }

  @Test func test_failedChecks_exit14AndAreAllListed() throws {
    let world = try HostWorld()

    let status = try plan(world, answers().replacingOccurrences(of: "commline", with: "file"))

    #expect(status == 14, "errors: \(world.errors)")
    #expect(world.errors.contains("mailbox_folder_needed"), "\(world.errors)")
    #expect(!FileManager.default.fileExists(atPath: world.root + "/plan.json"), "nothing written")
  }

  private static func running(_ world: HostWorld) throws {
    let layout = HostLayout(home: URL(fileURLWithPath: world.home, isDirectory: true))
    try FileManager.default.createDirectory(
      at: layout.binFolder, withIntermediateDirectories: true)
    try Data().write(to: layout.serviceBinary)
    world.launchd.holds(
      LoadedJob(plistPath: layout.plistURL.path, programPath: layout.serviceBinary.path))
  }

  @Test func test_withCommlineRunning_theRightsItHoldsAreListed() throws {
    let world = try HostWorld(service: {
      FakeConnection { request in
        let grant: WireValue = .object([
          "id": .integer(1), "reader_kind": .string("principal"), "reader": .string("p1"),
          "target_kind": .string("family"), "target": .string("demo"), "revoked": .bool(false),
        ])
        let principal: WireValue = .object([
          "id": .string("p1"), "family": .string("other"), "name": .string("watcher"),
        ])
        switch request.operation {
        case "grant.list": return .success(.object(["grants": .array([grant])]))
        case "principal.list": return .success(.object(["principals": .array([principal])]))
        default: return .success(.object(["rules": .array([])]))
        }
      }
    })
    try Self.running(world)
    try Data("token\n".utf8).write(to: URL(fileURLWithPath: world.root + "/owner.token"))
    chmod(world.root + "/owner.token", 0o600)

    let status = try plan(world, extra: ["--token-file", world.root + "/owner.token"])

    #expect(status == 0, "errors: \(world.errors)")
    #expect(world.output.contains("other/watcher"), "the reader by name: \(world.output)")
  }

  @Test func test_withCommlineRunning_theOwnerTokenOfTheInstallIsRead() throws {
    let world = try HostWorld(service: {
      FakeConnection { request in
        switch request.operation {
        case "grant.list": return .success(.object(["grants": .array([])]))
        case "principal.list": return .success(.object(["principals": .array([])]))
        default: return .success(.object(["rules": .array([])]))
        }
      }
    })
    try Self.running(world)
    let token = HostLayout(home: URL(fileURLWithPath: world.home)).ownerTokenURL
    try FileManager.default.createDirectory(
      at: token.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("token\n".utf8).write(to: token)
    chmod(token.path, 0o600)

    #expect(try plan(world) == 0, "as apply does: \(world.errors)")
  }

  @Test func test_withCommlineRunning_andNoToken_itExits10() throws {
    let world = try HostWorld()
    try Self.running(world)

    #expect(try plan(world) == 10, "errors: \(world.errors)")
    #expect(!FileManager.default.fileExists(atPath: world.root + "/plan.json"), "nothing written")
  }
}

extension SetupPlanCommandTests {
  @Test func test_theNextCommand_namesTheHomeOfThePlan() throws {
    let world = try HostWorld()

    let status = try plan(world)

    #expect(status == 0, "errors: \(world.errors)")
    let command = "commline setup apply --plan \(world.root)/plan.json --home \(world.home)"
    #expect(world.output.contains(command), "\(world.output)")
  }
}
