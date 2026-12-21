import AgentMailShared
import Foundation

/// `mail-settings remove-agent`: takes one agent out of the master file and removes its generated
/// view script. Its mailbox, cursor, state folder, token file and principal are left and named.
enum RemoveAgentTool {
  static let boolean: Set<String> = ["--abandon-mail", "--dry-run"]

  /// Mail that has not been handled. `nil` in a count: it could not be counted.
  private struct Waiting {
    var file: Int? = 0
    var commline: Int? = 0
    var complaints: [String] = []

    var refusal: (code: String, message: String)? {
      let (inFile, onCommline) = (file ?? 0, commline ?? 0)
      if inFile + onCommline > 0 {
        return (
          "mail_waiting",
          "\(inFile) file entries and \(onCommline) commline copies are waiting"
        )
      }
      guard file != nil, commline != nil else {
        return ("mail_unknown", "mail cannot be counted: " + complaints.joined(separator: "; "))
      }
      return nil
    }

    var document: [String: Any] {
      [
        "file": file.map { $0 as Any } ?? NSNull(),
        "commline": commline.map { $0 as Any } ?? NSNull(),
      ]
    }
  }

  static func run(_ options: KitArguments, dependencies: KitDependencies) async throws -> KitResult
  {
    guard options.positional.count == 1, let name = options.positional.first else {
      throw KitUsage("remove-agent needs one agent name")
    }
    let store = MasterStore(
      directory: options.settingsDir, writer: dependencies.writer, clock: dependencies.clock)
    let (master, bytes) = try store.load()
    let agent = master.agents[name]
    var change = AgentChange(
      name: name, family: agent?.family ?? "", options: options, dependencies: dependencies,
      entry: FlipEntry(
        tool: KitTool.settings.rawValue, agent: name, family: agent?.family,
        from: agent?.mode.rawValue ?? "absent", to: "absent"), basedOn: bytes)
    change.blank = ["waiting": NSNull(), "left": [String]()]
    guard let agent else { return change.refuse("unknown_agent", "there is no agent \(name)") }

    if let holder = listing(name, in: master) {
      return change.refuse("listed_as_contact", "\(holder) lists \(name) as a contact")
    }
    let abandon = options.flags.contains("--abandon-mail")
    var waiting = await count(agent, master: master, dependencies: dependencies, options: options)
    if let refusal = waiting.refusal, !abandon {
      return refuse(change, refusal, waiting)
    }

    let new = try MasterEdit.removing(name, from: master)
    guard MasterEdit.changesOnly(agent: name, family: agent.family, from: bytes, to: new) else {
      return change.refuse("unexpected_change", "the change would touch more than \(name)")
    }
    let ownScript = isGenerated(change.scriptPath, for: name)
    let left = remains(of: agent, script: ownScript ? nil : change.scriptPath)
    if options.flags.contains("--dry-run") {
      return report(change, agent, waiting, left: left, ownScript: ownScript, done: false)
    }
    guard dependencies.terminal.isInteractive else {
      return change.refuse(
        "no_terminal", "this tool needs a terminal: run it yourself, not from a script")
    }
    let question =
      "Remove \(name) from family \(agent.family)\n"
      + (abandon
        ? "Mail waiting for it will have no reader. Type the agent name to confirm: "
        : "Remove it? [y/N] ")
    let answer = dependencies.terminal.ask(question)
    let agreed = abandon ? answer == name : ["y", "yes"].contains(answer?.lowercased() ?? "")
    guard agreed else { return change.refuse("declined", "not confirmed") }

    // The person may have taken long: mail that came meanwhile counts.
    waiting = await count(agent, master: master, dependencies: dependencies, options: options)
    if let refusal = waiting.refusal, !abandon {
      return refuse(change, refusal, waiting)
    }
    let warning = try await change.store.commit(new, entry: change.entry, basedOn: bytes) { _ in
      // The removed agent has no view to read back; the store has parsed what it wrote.
    }
    if ownScript, unlink(change.scriptPath) != 0, errno != ENOENT {
      throw KitFailure(
        code: "write_failed",
        message: "\(name) is removed, but \(change.scriptPath) stays (errno \(errno))")
    }
    return KitRender.warning(
      report(change, agent, waiting, left: left, ownScript: ownScript, done: true), warning)
  }

  private static func refuse(
    _ change: AgentChange, _ refusal: (code: String, message: String), _ waiting: Waiting
  ) -> KitResult {
    change.refuse(refusal.code, refusal.message, more: ["waiting": waiting.document])
  }

  private static func listing(_ name: String, in master: MasterFile) -> String? {
    let agents = master.raw["agents"] as? [String: Any] ?? [:]
    return agents.keys.sorted().first { holder in
      holder != name
        && ((agents[holder] as? [String: Any])?["contacts"] as? [String])?.contains(name) == true
    }
  }

  private static func count(
    _ agent: MasterFile.Agent, master: MasterFile, dependencies: KitDependencies,
    options: KitArguments
  ) async -> Waiting {
    var waiting = Waiting()
    let timeout = Duration.seconds(options.channelTimeoutSeconds)
    let complaints = Complaints()
    if let mailbox = agent.file?.mailbox {
      var info = stat()
      if lstat(mailbox, &info) != 0 {
        // A mailbox that is not there says nothing about the mail of a file agent.
        if agent.mode != .commline {
          waiting.file = nil
          complaints.add("\(mailbox) cannot be read (errno \(errno))")
        }
      } else {
        waiting.file = await AgentActivity.unhandledFileEntries(
          master: master, agent: agent.name, timeout: timeout, complain: { complaints.add($0) })
      }
    }
    if agent.commline != nil {
      let checks = RetireChecks(
        runner: dependencies.runner, timeout: timeout,
        nowMs: Int(dependencies.clock.nowMs()))
      do {
        waiting.commline = try await checks.commlinePending(agent: agent, master: master)
      } catch {
        waiting.commline = nil
        complaints.add("\(error)")
      }
    }
    waiting.complaints = complaints.all
    return waiting
  }

  /// Whether the file is, byte for byte, the script this kit writes.
  private static func isGenerated(_ path: String, for name: String) -> Bool {
    guard ViewScript.isSafe(agent: name) else { return false }
    do {
      return try NoFollow.readData(path) == Data(ViewScript.text(agent: name).utf8)
    } catch {
      // Gone or unreadable: it is not ours to delete.
      return false
    }
  }

  private static func remains(of agent: MasterFile.Agent, script: String?) -> [String] {
    var paths = [agent.file?.mailbox, agent.file?.seen, agent.stateDir, agent.commline?.tokenFile]
      .compactMap { $0 }
    if let script { paths.append(script) }
    return paths.filter { FileManager.default.fileExists(atPath: $0) }
  }

  private static func report(
    _ change: AgentChange, _ agent: MasterFile.Agent, _ waiting: Waiting, left: [String],
    ownScript: Bool, done: Bool
  ) -> KitResult {
    if change.options.json {
      return change.document(
        done ? "removed" : "would_remove", more: ["waiting": waiting.document, "left": left])
    }
    var lines = [
      "\(done ? "removed" : "would remove") \(change.name) from \(change.store.masterPath)"
    ]
    if ownScript { lines.append("\(done ? "deleted" : "would delete") \(change.scriptPath)") }
    lines += left.map { "left \($0)" }
    if let commline = agent.commline {
      lines.append(
        "left principal \(commline.principalID): to stop it, "
          + "commline principal disable \(commline.principalID)")
    }
    return KitRender.done(lines.joined(separator: "\n") + "\n")
  }
}
