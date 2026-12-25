import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

private struct Report {
  let status: Int32
  let checks: [[String: Any]]

  func state(_ id: String, _ subject: String) -> String? {
    check(id, subject)?["state"] as? String
  }

  func check(_ id: String, _ subject: String) -> [String: Any]? {
    checks.first { $0["id"] as? String == id && $0["subject"] as? String == subject }
  }

  var notOK: [[String: Any]] { checks.filter { $0["state"] as? String != "ok" } }
}

extension HookedWorld {
  /// The master file as `mail-settings apply` leaves it for agents on commline. The tool itself
  /// asks on a terminal, which no test answers, and its own tests cover what it writes.
  fileprivate func writeMailSettings() throws {
    #expect(!mailTool.words.isEmpty, "apply asked for the mail tool")
    let ids = try principals()
    var agents: [String: Any] = [:]
    for (name, _) in Self.agents {
      let id = try #require(ids[name], "a principal")
      agents[name] = [
        "family": "demo", "mode": "commline",
        "state_dir": home.appendingPathComponent(".local/state/agent-mail/\(name)").path,
        "commline": [
          "binary": layout.clientBinary.path, "store": layout.storeFolder.path, "principal_id": id,
          "token_file": layout.storeFolder.appendingPathComponent("agents/\(id).token").path,
        ],
      ]
    }
    let folder = home.appendingPathComponent(".config/agent-mail")
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let master = folder.appendingPathComponent("agents_settings.json")
    try JSONSerialization.data(
      withJSONObject: ["version": 1, "families": ["demo": [String: Any]()], "agents": agents]
    ).write(to: master)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: master.path)
  }

  /// Each command of a `fix`, in order, as a person would paste it.
  fileprivate func run(commandsOf check: [String: Any]?) throws {
    let commands = try #require(check?["fix"] as? [String], "a fix: \(String(describing: check))")
    try #require(!commands.isEmpty, "there is a command")
    for command in commands {
      let child = try Child(
        URL(fileURLWithPath: "/bin/sh"), ["-c", command],
        environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"])
      try #require(
        child.waitForExit() == 0, "\(command): \(child.standardOutput)\(child.standardError)")
    }
  }

  fileprivate func doctor(_ extra: [String] = []) throws -> Report {
    var output = ""
    let connect: @Sendable (String) -> any ServiceConnection = {
      SocketServiceConnection(socketPath: $0)
    }
    let host = SystemHostCommands(
      executableFolder: try builtExecutable("commline").deletingLastPathComponent(), userID: 501,
      defaultHome: home, launchd: installed.launchd, connect: connect, hasTerminal: { true },
      askPerson: { _ in "y" }, runTool: { _, _, _ in 0 })
    let status = CommandRunner(
      connect: connect, tokenReader: TokenReader(standardInput: { nil }),
      standardOutput: { output += $0 + "\n" }, standardError: { output += $0 + "\n" }, host: host
    ).run(["setup", "doctor", "--json"] + extra)
    let line = try #require(output.split(separator: "\n").last, "an answer: \(output)")
    let document = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
    let checks = try #require(document?["checks"] as? [[String: Any]], "checks: \(output)")
    return Report(status: status, checks: checks)
  }
}

struct DoctorEndToEndTests {
  @Test func test_doctorSaysOkForWhatSetupMade_andNamesEachThingBrokenAfterwards() async throws {
    var made = try await HookedWorld()
    made.instructions = true
    let world = made

    try await offPool { try world.planApplyAndLink() }
    try await offPool { try world.writeMailSettings() }

    try await offPool {
      let well = try world.doctor()
      let bad = well.checks.filter { $0["state"] as? String == "problem" }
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

      // The command for an agent missing from the mail settings is one the tool takes.
      let master = world.home.appendingPathComponent(".config/agent-mail/agents_settings.json")
      let entries = try Data(contentsOf: master)
      var document = try #require(
        try JSONSerialization.jsonObject(with: entries) as? [String: Any], "a document")
      var agents = try #require(document["agents"] as? [String: Any], "agents")
      agents["claude"] = nil
      document["agents"] = agents
      try JSONSerialization.data(withJSONObject: document).write(to: master)
      let missing = try world.doctor()
      let fix = try #require(
        (missing.check("agent.mail_settings", "claude")?["fix"] as? [String])?.first,
        "\(missing.notOK)")
      let child = try Child(
        URL(fileURLWithPath: "/bin/sh"), ["-c", fix + " --dry-run"],
        environment: ["HOME": world.home.path, "PATH": "/usr/bin:/bin"])
      #expect(child.waitForExit() == 0, "\(fix): \(child.standardOutput)\(child.standardError)")
      try entries.write(to: master)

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

      // The printed commands, run as they are, bring the agent back.
      try world.run(commandsOf: disabled.check("agent.principal", "claude"))
      let enabled = try world.doctor()
      #expect(enabled.state("agent.principal", "claude") == "ok", "\(enabled.notOK)")
      #expect(enabled.state("agent.token", "claude") == "ok", "\(enabled.notOK)")

      try FileManager.default.removeItem(atPath: token)
      let gone = try world.doctor()
      try world.run(commandsOf: gone.check("agent.token", "claude"))
      let back = try world.doctor()
      #expect(back.state("agent.token", "claude") == "ok", "\(back.notOK)")
    }
  }
}
