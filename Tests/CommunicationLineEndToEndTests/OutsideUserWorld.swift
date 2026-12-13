import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// Agents of one family as an outside user has them: the installed mail programs, a settings script
/// per agent under a temporary home and, for the file channel, one mailbox file. A run gets that
/// home, a bare `PATH` and nothing else of this machine.
final class OutsideUser: @unchecked Sendable {
  enum Way: String {
    case file, commline, dual

    var usesFile: Bool { self != .commline }
    var usesCommline: Bool { self != .file }
  }

  struct Run {
    let status: Int32
    let out: String
    let err: String

    func json() throws -> [String: Any] {
      try #require(
        try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any],
        "not a JSON object: \(out) \(err)")
    }
  }

  struct Agent {
    let name: String
    let role: String
    var principalID = ""
    var tokenFile = ""
  }

  let way: Way
  let home: URL
  private(set) var agents: [String: Agent] = [:]
  /// Holds the temporary home, and for commline the service, for as long as the test runs.
  private var installed: InstalledWorld?
  private let folder: ShortFolder?

  var mailbox: URL { home.appendingPathComponent("box/MAILBOX.md") }

  private init(way: Way, home: URL, folder: ShortFolder?) {
    self.way = way
    self.home = home
    self.folder = folder
  }

  /// Installs, makes the agents and writes their settings. For `.file` only the mail programs are
  /// installed, from a folder that holds no `commline` and is removed afterwards.
  static func start(_ way: Way, _ names: [String] = ["alice", "bob"]) async throws -> OutsideUser {
    let user: OutsideUser
    if way.usesCommline {
      let world = try InstalledWorld()
      _ = try await world.install()
      user = OutsideUser(way: way, home: world.home.url, folder: nil)
      user.installed = world
      for (index, name) in names.enumerated() {
        let report = try await world.addAgent(family: "fam", name: name)
        user.agents[name] = Agent(
          name: name, role: "ROLE\(index)", principalID: report.principalID,
          tokenFile: report.tokenFile)
      }
    } else {
      let folder = ShortFolder()
      try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
      user = OutsideUser(way: way, home: folder.url, folder: folder)
      let destination = folder.url
      try await offPool { try installMailOnly(into: destination) }
      for (index, name) in names.enumerated() {
        user.agents[name] = Agent(name: name, role: "ROLE\(index)")
      }
    }
    try user.writeMailbox()
    for name in names { try user.writeSettings(name) }
    return user
  }

  private static func installMailOnly(into home: URL) throws {
    let release = ShortFolder()
    try FileManager.default.createDirectory(at: release.url, withIntermediateDirectories: true)
    for name in MailLayout.programNames {
      try FileManager.default.copyItem(
        at: try builtExecutable(name), to: release.url.appendingPathComponent(name))
    }
    _ = try Installer(
      layout: HostLayout(home: home), executableFolder: release.url, userID: 501,
      launchd: ProcessLaunchd(), readiness: TimedReadiness(),
      connect: { SocketServiceConnection(socketPath: $0) }
    ).installMailPrograms()
  }

  private func writeMailbox() throws {
    let box = home.appendingPathComponent("box", isDirectory: true)
    try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
    if way.usesFile { try Data().write(to: mailbox) }
  }

  // MARK: - Settings

  /// Writes the settings document of `name` and the script that prints it. `commline` replaces the
  /// installed program, for a test that stands between the agent and the service.
  /// `strangers` are left out of the peers; `principalID` replaces the agent's own in its settings.
  func writeSettings(
    _ name: String, commline: String? = nil, strangers: Set<String> = [], principalID: String? = nil
  ) throws {
    let me = try #require(agents[name], "no agent \(name)")
    let box = home.appendingPathComponent("box", isDirectory: true)
    var document: [String: Any] = [
      "version": 1, "agent": name, "family": "fam", "mode": way.rawValue,
      "state_dir": home.appendingPathComponent("state/\(name)").path,
      "peers": agents.values.filter { $0.name != name && !strangers.contains($0.name) }.map {
        peer -> [String: Any] in
        var entry: [String: Any] = ["name": peer.name, "role": peer.role, "mode": way.rawValue]
        if way.usesCommline { entry["principal_id"] = peer.principalID }
        return entry
      },
    ]
    if way.usesFile {
      document["file"] = [
        "format": "markdown-headers", "arrow": "->", "mailbox": mailbox.path, "role": me.role,
        "seen": box.appendingPathComponent("\(me.role).seen").path,
        "lock": box.appendingPathComponent("append.lock").path,
      ]
    }
    if way.usesCommline {
      let layout = HostLayout(home: home)
      document["commline"] = [
        "binary": commline ?? layout.clientBinary.path, "store": layout.storeFolder.path,
        "principal_id": principalID ?? me.principalID, "token_file": me.tokenFile,
      ]
    }
    let settings = home.appendingPathComponent(".config/agent-mail", isDirectory: true)
    try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
    let data = settings.appendingPathComponent("\(name).json")
    try JSONSerialization.data(withJSONObject: document).write(to: data)
    let script = settings.appendingPathComponent("agents_settings_\(name).sh")
    try Data("#!/bin/bash\ncat '\(data.path)'\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
  }

  // MARK: - The installed program

  /// Starts the installed `agent-mail` as `name` and returns at once.
  func spawn(
    _ name: String, _ arguments: [String], input: String = "", directory: URL? = nil
  ) throws -> Child {
    try Child(
      MailLayout(home: home).program("agent-mail"), ["--as", name] + arguments, input: input,
      environment: ["HOME": home.path, "PATH": "/usr/bin:/bin", "LC_ALL": "C"],
      directory: directory)
  }

  func run(_ name: String, _ arguments: [String], input: String = "") async throws -> Run {
    try await finish(try spawn(name, arguments, input: input))
  }

  func finish(_ child: Child) async throws -> Run {
    guard let status = await child.waitForExit(seconds: 30) else {
      child.terminate()
      throw ProcessError.didNotStart("agent-mail did not finish in 30 s: \(child.standardError)")
    }
    return Run(status: status, out: child.standardOutput, err: child.standardError)
  }

  func send(
    _ from: String, to: String, subject: String, body: String, options: [String] = []
  ) async throws -> Run {
    try await run(
      from,
      options
        + ["--json", "send", "--to", to, "--tag", "T", "--subject", subject, "--body-file", "-"],
      input: body)
  }

  /// The items of the inbox of `name`, which must have answered in full.
  func inbox(_ name: String) async throws -> [[String: Any]] {
    let listed = try await run(name, ["--json", "inbox"])
    try #require(listed.status == 0, "inbox of \(name): \(listed.status) \(listed.err)")
    return try #require(try listed.json()["items"] as? [[String: Any]], "items: \(listed.out)")
  }

  /// The mail ids the installed `commline` still holds for `name`.
  func pendingOnCommline(_ name: String) async throws -> [String] {
    let world = try #require(installed, "no commline in this world")
    return try await world.inboxIDs(tokenFile: try #require(agents[name]).tokenFile)
  }

  /// How many entries of the mailbox carry `mailID`.
  func entries(of mailID: String) throws -> Int {
    try String(contentsOf: mailbox, encoding: .utf8)
      .components(separatedBy: "Mail-Id: \(mailID)").count - 1
  }

  /// Waits until `condition` holds, for at most `seconds`.
  static func wait(
    seconds: Double = 20, for what: String, until condition: () async throws -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while try await !condition() {
      try #require(ContinuousClock.now < deadline, "\(what) did not happen in \(seconds) s")
      try await Task.sleep(for: .milliseconds(50))
    }
  }
}
