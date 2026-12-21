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
        : try await CommlineAgentRequest.make(
          name, family: family, options: options, master: master, dependencies: dependencies)
    } catch let refusal as KitFailure {
      return change.refuse(refusal.code, refusal.message)
    }
    if let existing = (master.raw["agents"] as? [String: Any])?[name] as? [String: Any] {
      return unchangedOrTaken(change, existing: existing, request: request)
    }

    let observer = options.values["--observer-token-file"]
    if let observer, let set = master.families[family]?.observerTokenFile, set != observer {
      return change.refuse("observer_token_differs", "family \(family) already names \(set)")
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
    if observer == nil, master.families[family]?.observerTokenFile == nil, request.mode == .file {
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
      + planned.map { "  write \($0)\n" }.joined() + "Add it? [y/N] "
    let answer = dependencies.terminal.ask(question)?.lowercased()
    guard answer == "y" || answer == "yes" else {
      return change.refuse("declined", "not confirmed")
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

  private static func unchangedOrTaken(
    _ change: AgentChange, existing: [String: Any], request: Request
  ) -> KitResult {
    let same = request.fields.allSatisfy { key, value in
      (existing[key] as? NSObject)?.isEqual(value) == true
    }
    guard same, existing["family"] as? String == change.family else {
      return change.refuse("agent_exists", "\(change.name) is there with other values")
    }
    if change.options.json { return change.document("unchanged") }
    return KitRender.done("\(change.name) is already there: nothing changed\n")
  }

  private static func write(_ new: Data, change: AgentChange, request: Request) async throws
    -> String?
  {
    if let mailbox = request.createMailbox { try createMailbox(mailbox) }
    let script = change.scriptPath
    let hadScript = try NoFollow.exists(script)
    do {
      try AtomicFile.replace(
        path: script, with: Data(try ViewScript.text(agent: change.name).utf8), mode: 0o700)
    } catch {
      throw KitFailure(code: "write_failed", message: "\(error)")
    }
    let runner = change.dependencies.runner
    let timeout = Duration.seconds(change.options.channelTimeoutSeconds)
    let directory = change.options.settingsDir
    let (family, mode) = (change.family, request.mode)
    do {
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
    } catch {
      // The script of an agent the master does not hold is only a leftover.
      if !hadScript, unlink(script) != 0, errno != ENOENT {
        throw KitFailure(
          code: "write_failed", message: "\(error); \(script) stays (errno \(errno))")
      }
      throw error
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
