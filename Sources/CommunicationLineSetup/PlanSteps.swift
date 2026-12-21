import CommunicationLineInstall
import CryptoKit
import Foundation

/// The commands `setup apply` will run, in order. `<principal:name>` and `<token:name>` stand for
/// what only the run itself learns.
struct PlanSteps {
  let home: URL
  let discovery: DiscoveryReport
  let files: any FileProbe

  private static let hashLimit = 8 << 20

  private var layout: HostLayout { HostLayout(home: home) }

  private var master: String { discovery.mailKit.masterPath }

  private var settings: [String] {
    ["--settings-dir", settingsFolder]
  }

  private var settingsFolder: String { (master as NSString).deletingLastPathComponent }

  func steps(_ answers: SetupAnswers, seats: MailboxSeats) throws -> [SetupPlan.Step] {
    var steps = try install(answers)
    let onFile = Set(seats.boxes.flatMap(\.seats).map(\.agent.name))
    let onCommline = answers.groups.flatMap { group in
      group.agents.filter { !onFile.contains($0.name) }.map { (group.name, $0) }
    }
    for (group, agent) in onCommline { steps.append(try add(agent, group: group)) }
    steps += rights(answers)
    if discovery.mailKit.master == .absent {
      steps.append(
        try step(
          "mail-settings", ["init"] + settings, writes: [master], createsIn: [settingsFolder]))
    }
    for box in seats.boxes {
      for (index, seat) in box.seats.enumerated() {
        var arguments =
          [
            "add-agent", seat.agent.name, "--family", seat.group, "--mailbox", box.path, "--role",
            seat.role,
          ] + seated(seat.agent.name)
        let creates = box.creates && index == 0
        if creates { arguments.append("--create-mailbox") }
        var folders = [settingsFolder]
        if creates { folders.append((box.path as NSString).deletingLastPathComponent) }
        steps.append(
          try step(
            "mail-settings", arguments,
            writes: [master, script(seat.agent.name)] + (creates ? [box.path] : []),
            createsIn: folders))
      }
    }
    for (group, agent) in onCommline {
      steps.append(
        try step(
          "mail-settings",
          [
            "add-agent", agent.name, "--family", group, "--principal", "<principal:\(agent.name)>",
            "--token-file", "<token:\(agent.name)>", "--store", layout.storeFolder.path,
          ] + seated(agent.name), writes: [master, script(agent.name)],
          createsIn: [settingsFolder]))
    }
    return steps
  }

  /// The script `add-agent` writes for an agent.
  private func script(_ name: String) -> String {
    settingsFolder + "/agents_settings_\(name).sh"
  }

  /// Where the read position of an agent is kept, and which master it goes into.
  private func seated(_ name: String) -> [String] {
    ["--state-dir", home.appendingPathComponent(".local/state/agent-mail/\(name)").path] + settings
  }

  private func install(_ answers: SetupAnswers) throws -> [SetupPlan.Step] {
    let mailOnly = answers.channel == .file
    let needed =
      mailOnly ? discovery.mailKit.state == .absent : discovery.commline.state != .running
    guard needed else { return [] }
    let mail = MailLayout(home: home)
    // The install of the service places the mail programs too.
    let writes =
      mailOnly
      ? [mail.manifestURL] : [layout.manifestURL, layout.plistURL, mail.manifestURL]
    let folders = mailOnly ? [mail.folder] : [layout.supportFolder, mail.folder]
    let arguments = ["install"] + (mailOnly ? ["--mail-only"] : []) + ["--home", home.path]
    return [
      try step(
        "commline", arguments, writes: writes.map(\.path), createsIn: folders.map(\.path))
    ]
  }

  private func add(_ agent: SetupAnswers.Agent, group: String) throws -> SetupPlan.Step {
    var arguments = [
      "agent", "add", "--store", layout.storeFolder.path, "--family", group, "--name", agent.name,
      "--home", home.path,
    ]
    if let label = agent.label { arguments += ["--role", label] }
    var writes: [String] = []
    if agent.client == .claudeCode {
      arguments += ["--client", "claude-code"]
      writes.append(AgentSetup.commandFile(named: agent.name, in: layout).path)
      // The manifest lists the command file.
      writes.append(layout.manifestURL.path)
    }
    return try step("commline", arguments, writes: writes, createsIn: [layout.storeFolder.path])
  }

  private func rights(_ answers: SetupAnswers) -> [SetupPlan.Step] {
    let grants = answers.reads.map { read in
      let target =
        switch read.target {
        case .agent(let agent): ["--target-principal", "<principal:\(agent)>"]
        case .group(let group): ["--target-family", group]
        }
      return ["grant", "add", "--reader-principal", "<principal:\(read.reader)>"] + target
    }
    let rules = answers.sendsAcross.map { ["rule", "add", $0.fromGroup, $0.toGroup] }
    let store = ["--store", layout.storeFolder.path]
    return (grants + rules).map {
      .init(
        program: "commline", arguments: $0 + store, writes: [],
        createsIn: [layout.storeFolder.path])
    }
  }

  /// Apply refuses when a file is no longer as it was, so its hash goes into the plan.
  private func step(
    _ program: String, _ arguments: [String], writes: [String], createsIn: [String]
  ) throws -> SetupPlan.Step {
    let writes = try writes.map { path in
      var before: String?
      if files.kind(of: path) != .absent {
        before = Self.hex(try files.contents(of: path, limit: Self.hashLimit))
      }
      return SetupPlan.Write(path: path, before: before)
    }
    return .init(program: program, arguments: arguments, writes: writes, createsIn: createsIn)
  }

  static func hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
