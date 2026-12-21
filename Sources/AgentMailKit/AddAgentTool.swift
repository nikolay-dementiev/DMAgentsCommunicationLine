import AgentMailDomain
import AgentMailShared
import Foundation

/// `mail-settings add-agent`: puts one agent into the master file and writes its view script.
/// Other agents, their mailboxes and their cursors are not written.
enum AddAgentTool {
  static let valued: Set<String> = [
    "--family", "--mailbox", "--role", "--arrow", "--state-dir", "--observer-token-file",
    "--principal", "--token-file", "--store", "--binary",
  ]
  static let boolean: Set<String> = ["--create-mailbox", "--dry-run"]

  /// The agent as the command line asks for it.
  struct Request {
    let mode: Mode
    var fields: [String: Any]
    /// The mailbox to create, when it is absent and that was asked for.
    var createMailbox: String?
    var notes: [String] = []
  }

  static func run(_ options: KitArguments, dependencies: KitDependencies) async throws -> KitResult
  {
    guard options.positional.count == 1, let name = options.positional.first else {
      throw KitUsage("add-agent needs one agent name")
    }
    guard let family = options.values["--family"] else { throw KitUsage("--family is needed") }
    let control = CharacterSet.controlCharacters
    guard
      !([name] + options.values.values).contains(where: {
        $0.unicodeScalars.contains(where: control.contains)
      })
    else { throw KitUsage("a value holds control characters") }
    let store = MasterStore(
      directory: options.settingsDir, writer: dependencies.writer, clock: dependencies.clock)
    let (master, bytes) = try store.load()
    let mode = try mode(of: options)
    var change = AgentChange(
      name: name, family: family, options: options, dependencies: dependencies,
      entry: FlipEntry(
        tool: KitTool.settings.rawValue, agent: name, family: family, from: "absent",
        to: mode.rawValue), basedOn: bytes)

    change.blank = ["mode": mode.rawValue, "written": [String]()]

    var request: Request
    do {
      request =
        mode == .file
        ? try FileAgentRequest.make(name, family: family, options: options, master: master)
        : try CommlineAgentRequest.make(name, family: family, options: options, master: master)
    } catch let refusal as KitFailure {
      return change.refuse(refusal.code, refusal.message)
    }
    let observer = options.values["--observer-token-file"]
    let known = master.families[family]?.observerTokenFile
    if let observer, let known, known != observer {
      return change.refuse("observer_token_differs", "family \(family) already names \(known)")
    }
    if let existing = (master.raw["agents"] as? [String: Any])?[name] as? [String: Any] {
      // The same agent is left alone, unless its family gets the observer token it lacks.
      guard isSame(existing, as: request.fields, family: family), observer != nil, known == nil
      else { return unchangedOrTaken(change, existing: existing, request: request) }
      request.fields = existing
      request.createMailbox = nil
    }
    if let refusal = AgentOwnership.refusal(of: name, fields: request.fields, in: master) {
      return change.refuse(refusal.code, refusal.message)
    }
    if try NoFollow.exists(change.scriptPath), !isGenerated(change.scriptPath, for: name) {
      return change.refuse(
        "script_exists", "\(change.scriptPath) is not a script of this kit: move it away first")
    }
    let new = try MasterEdit.adding(
      name, fields: request.fields, family: family, observerToken: observer, to: master)
    do {
      _ = try MasterFile.parse(new)
    } catch {
      return change.refuse("agent_invalid", "\(error)")
    }
    guard MasterEdit.changesOnly(agent: name, family: family, from: bytes, to: new) else {
      return change.refuse("unexpected_change", "the change would touch more than \(name)")
    }
    if observer == nil, known == nil, request.mode == .file {
      request.notes.append(
        "family \(family) has no observer token file: its agents cannot flip to commline "
          + "until one is added (--observer-token-file)")
    }

    var planned = [store.masterPath, change.scriptPath]
    if let mailbox = request.createMailbox { planned.append(mailbox) }
    if options.flags.contains("--dry-run") {
      return report(change, request, result: "would_add", paths: planned)
    }
    guard dependencies.terminal.isInteractive else {
      return change.refuse(
        "no_terminal", "this tool needs a terminal: run it yourself, not from a script")
    }
    let question =
      "Add \(name) to family \(family) (\(request.mode.rawValue))\n"
      + recorded(request.fields, observer: observer).map { "  \($0)\n" }.joined()
      + planned.map { "  write \($0)\n" }.joined() + "Add it? [y/N] "
    let answer = dependencies.terminal.ask(question)?.lowercased()
    guard answer == "y" || answer == "yes" else {
      return change.refuse("declined", "not confirmed")
    }
    if request.mode == .commline, let token = observer ?? known {
      do {
        try await CommlineAgentRequest.look(
          for: request.fields, family: family, observer: token, options: options,
          dependencies: dependencies)
      } catch let refusal as KitFailure {
        return change.refuse(refusal.code, refusal.message)
      }
    }
    let warning = try await write(new, change: change, request: request)
    return KitRender.warning(report(change, request, result: "added", paths: planned), warning)
  }

  private static func mode(of options: KitArguments) throws -> Mode {
    let file = options.values["--mailbox"] != nil || options.values["--role"] != nil
    let commline = options.values["--principal"] != nil || options.values["--token-file"] != nil
    guard file != commline else {
      throw KitUsage("give either --mailbox and --role, or --principal and --token-file")
    }
    return file ? .file : .commline
  }

  static func stateDir(of name: String, options: KitArguments) throws -> String {
    guard
      let folder = options.values["--state-dir"]
        ?? options.home.map({ "\($0)/.local/state/agent-mail/\(name)" })
    else { throw KitUsage("give --state-dir, or set HOME") }
    return folder
  }

  /// Every value the master gets, for the person to read before agreeing.
  private static func recorded(_ fields: [String: Any], observer: String?) -> [String] {
    var lines = ["state_dir: \(fields["state_dir"] as? String ?? "")"]
    for channel in ["file", "commline"] {
      let values = fields[channel] as? [String: String] ?? [:]
      lines += values.keys.sorted().map { "\(channel).\($0): \(values[$0] ?? "")" }
    }
    if let observer { lines.append("observer_token_file: \(observer)") }
    return lines
  }

  private static func isSame(_ existing: [String: Any], as fields: [String: Any], family: String)
    -> Bool
  {
    existing["family"] as? String == family
      && fields.allSatisfy { key, value in (existing[key] as? NSObject)?.isEqual(value) == true }
  }

  private static func isGenerated(_ path: String, for name: String) -> Bool {
    do {
      return try NoFollow.readData(path) == Data(ViewScript.text(agent: name).utf8)
    } catch {
      // Unreadable: not known to be ours.
      return false
    }
  }

  private static func unchangedOrTaken(
    _ change: AgentChange, existing: [String: Any], request: Request
  ) -> KitResult {
    guard isSame(existing, as: request.fields, family: change.family) else {
      return change.refuse("agent_exists", "\(change.name) is there with other values")
    }
    if change.options.json { return change.document("unchanged") }
    return KitRender.done("\(change.name) is already there: nothing changed\n")
  }

  private static func write(_ new: Data, change: AgentChange, request: Request) async throws
    -> String?
  {
    var madeMailbox: String?
    let script = change.scriptPath
    let hadScript = try NoFollow.exists(script)
    do {
      if let mailbox = request.createMailbox {
        try createMailbox(mailbox)
        madeMailbox = mailbox
      }
      return try await commit(new, change: change, request: request)
    } catch {
      let leftovers = takeBack(
        change, script: hadScript ? nil : script, mailbox: madeMailbox)
      guard leftovers.isEmpty else {
        throw KitFailure(
          code: "write_failed", message: "\(error); \(leftovers.joined(separator: ", ")) stays")
      }
      throw error
    }
  }

  /// Removes what was made for an agent the master does not hold, and names what could not go.
  private static func takeBack(_ change: AgentChange, script: String?, mailbox: String?) -> [String]
  {
    let master: MasterFile
    do {
      master = try change.store.load().file
    } catch {
      // Unknown whether the agent is there: nothing of it is removed.
      return [script, mailbox].compactMap { $0 }
    }
    guard master.agents[change.name] == nil else { return [] }
    var stays: [String] = []
    if let script, unlink(script) != 0, errno != ENOENT { stays.append(script) }
    if let mailbox,
      !master.agents.values.contains(where: {
        $0.file.map { AgentOwnership.samePath($0.mailbox, mailbox) } ?? false
      })
    {
      // Only while it is still empty: mail someone wrote into it is not thrown away.
      var info = stat()
      if lstat(mailbox, &info) == 0, info.st_size == 0, unlink(mailbox) != 0, errno != ENOENT {
        stays.append(mailbox)
      }
    }
    return stays
  }

  private static func commit(_ new: Data, change: AgentChange, request: Request) async throws
    -> String?
  {
    do {
      try AtomicFile.replace(
        path: change.scriptPath, with: Data(try ViewScript.text(agent: change.name).utf8),
        mode: 0o700)
    } catch {
      throw KitFailure(code: "write_failed", message: "\(error)")
    }
    let runner = change.dependencies.runner
    let timeout = Duration.seconds(change.options.channelTimeoutSeconds)
    let directory = change.options.settingsDir
    let (family, mode) = (change.family, request.mode)
    return try await change.store.commit(new, entry: change.entry, basedOn: change.basedOn) {
      name in
      let source = ScriptSettingsSource(directory: directory, runner: runner, timeout: timeout)
      let settings: AgentSettings
      do {
        settings = try AgentSettings.parse(try await source.run(agent: name))
      } catch {
        throw KitFailure(
          code: "readback_failed", message: "the view script of \(name) failed: \(error)")
      }
      guard settings.family == family, settings.mode == mode else {
        throw KitFailure(
          code: "readback_mismatch", message: "the view script of \(name) shows something else")
      }
    }
  }

  private static func createMailbox(_ path: String) throws {
    do {
      try FileManager.default.createDirectory(
        atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      close(try NoFollow.open(path, flags: O_WRONLY | O_CREAT | O_EXCL))
    } catch {
      throw KitFailure(code: "write_failed", message: "\(path): \(error)")
    }
  }

  private static func report(
    _ change: AgentChange, _ request: Request, result: String, paths: [String]
  ) -> KitResult {
    if change.options.json {
      return change.document(result, more: ["written": paths])
    }
    let verb = result == "added" ? "wrote" : "would write"
    var lines = paths.map { "\(verb) \($0)" } + request.notes.map { "note: \($0)" }
    if result == "added" { lines.append("next: agent-mail --as \(change.name) status") }
    return KitRender.done(lines.joined(separator: "\n") + "\n")
  }
}
