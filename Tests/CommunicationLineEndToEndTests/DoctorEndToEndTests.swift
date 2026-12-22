import AgentMailKit
import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

private struct Yes: Terminal {
  var isInteractive: Bool { true }
  func ask(_ question: String) -> String? { "y" }
}

private struct Report {
  let status: Int32
  let checks: [[String: String]]

  func state(_ id: String, _ subject: String) -> String? {
    checks.first { $0["id"] == id && $0["subject"] == subject }?["state"]
  }

  var notOK: [[String: String]] { checks.filter { $0["state"] != "ok" } }
}

extension HookedWorld {
  /// What `mail-settings apply` would have done, with the words apply gave it.
  fileprivate func applyMailSettings() async throws {
    let words = mailTool.words
    try #require(!words.isEmpty, "apply asked for the mail tool")
    var dependencies = KitDependencies.live
    dependencies.terminal = Yes()
    let result = await KitMain.execute(
      tool: .settings, arguments: words, environment: ["HOME": home.path],
      dependencies: dependencies)
    try #require(result.status == 0, "mail settings: \(result.stdout)\(result.stderr)")
  }

  fileprivate func doctor(_ extra: [String] = []) throws -> Report {
    var output = ""
    let connect: @Sendable (String) -> any ServiceConnection = {
      SocketServiceConnection(socketPath: $0)
    }
    let host = SystemHostCommands(
      executableFolder: try builtExecutable("commline").deletingLastPathComponent(), userID: 501,
      defaultHome: home, launchd: installed.launchd, connect: connect, hasTerminal: { true },
      askPerson: { _ in "y" }, runTool: { _, _ in 0 })
    let status = CommandRunner(
      connect: connect, tokenReader: TokenReader(standardInput: { nil }),
      standardOutput: { output += $0 + "\n" }, standardError: { output += $0 + "\n" }, host: host
    ).run(["setup", "doctor", "--json"] + extra)
    let line = try #require(output.split(separator: "\n").last, "an answer: \(output)")
    let document = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
    let checks = try #require(document?["checks"] as? [[String: String]], "checks: \(output)")
    return Report(status: status, checks: checks)
  }
}

struct DoctorEndToEndTests {
  @Test func test_doctorSaysOkForWhatSetupMade_andNamesEachThingBrokenAfterwards() async throws {
    var made = try await HookedWorld()
    made.instructions = true
    let world = made

    try await offPool { try world.planApplyAndLink() }
    try await world.applyMailSettings()

    try await offPool {
      let well = try world.doctor()
      let bad = well.checks.filter { $0["state"] == "problem" }
      #expect(bad.isEmpty, "all is as setup left it: \(bad)")
      #expect(well.status == 0, "so it exits 0")

      let sent = try world.doctor(["--round-trip"])
      #expect(sent.state("agent.round_trip", "claude") == "ok", "\(sent.notOK)")

      // Each thing once, and put back.
      let file = world.folder("claude").appendingPathComponent("CLAUDE.local.md")
      let section = try Data(contentsOf: file)
      try Data("notes\n".utf8).write(to: file)
      #expect(try world.doctor().state("agent.instructions", "claude") == "problem", "section")
      try section.write(to: file)

      let id = try #require(try world.principals()["claude"], "its principal")
      let token = world.layout.storeFolder.appendingPathComponent("agents/\(id).token").path
      chmod(token, 0o644)
      #expect(try world.doctor().state("agent.token", "claude") == "problem", "token mode")
      chmod(token, 0o600)

      let settings = world.home.appendingPathComponent(".claude/settings.json")
      let hooked = try Data(contentsOf: settings)
      try Data("{}".utf8).write(to: settings)
      #expect(try world.doctor().state("agent.hook", "claude") == "problem", "hook entry")
      try hooked.write(to: settings)

      _ = try SocketServiceConnection(socketPath: world.layout.socketURL.path).exchange(
        WireRequest(
          token: world.token, operation: "principal.disable", arguments: ["principal": .string(id)])
      )
      let disabled = try world.doctor()
      #expect(disabled.state("agent.principal", "claude") == "problem", "\(disabled.notOK)")
      #expect(disabled.status == 18, "problems found")
    }
  }
}
