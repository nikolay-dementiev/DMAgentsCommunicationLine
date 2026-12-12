import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import Foundation

/// `mail-flip <agent> <mode>`: changes what one agent's mail does, after the checks.
enum FlipTool {
  static func run(
    _ arguments: [String], environment: [String: String], dependencies: KitDependencies
  ) async throws -> KitResult {
    let options = try KitArguments.parse(arguments, environment: environment)
    guard options.positional.count == 2 else { throw KitUsage("expected <agent> <mode>") }
    let name = options.positional[0]
    guard let mode = Mode(parsing: options.positional[1]) else {
      throw KitUsage("mode must be file, dual or commline")
    }
    let store = MasterStore(
      directory: options.settingsDir, writer: dependencies.writer, clock: dependencies.clock)
    let log = FlipsLog(directory: options.settingsDir, clock: dependencies.clock)
    let (master, bytes) = try store.load()
    guard let agent = master.agents[name] else { throw KitUsage("no agent named \(name)") }
    let entry = FlipEntry(
      tool: KitTool.flip.rawValue, agent: name, family: agent.family, from: agent.mode.rawValue,
      to: mode.rawValue)

    func refuse(_ code: String, _ message: String, unhandled: [String: Any?] = [:]) -> KitResult {
      let failure = KitFailure(code: code, message: message)
      let logged =
        (try? log.append(entry, result: "refused", failure: failure, before: bytes, after: bytes))
        != nil
      var result = refusal(
        name: name, from: agent.mode, to: mode, code: code, message: message,
        unhandled: unhandled, json: options.json)
      if !logged {
        result = KitResult(
          stdout: result.stdout, stderr: result.stderr + "flips.log could not be written\n",
          status: result.status)
      }
      return result
    }

    guard dependencies.terminal.isInteractive else {
      return refuse("no_terminal", "this tool needs a terminal: run it yourself, not from a script")
    }
    if master.families[agent.family]?.retired == true, mode != .commline {
      return refuse("family_retired", "family \(agent.family) is retired; edit the master by hand")
    }
    if agent.mode == mode {
      let missed = log.tryAppend(entry, result: "ok", failure: nil, before: bytes, after: bytes)
      return KitRender.warning(
        flipped(
          name, from: agent.mode, to: mode, result: "unchanged", unhandled: [:], readback: nil,
          bytes: bytes, options), missed)
    }

    if mode != .commline && agent.file == nil {
      return refuse(
        "file_channel_missing", "\(name) has no file channel, so it cannot be \(mode.rawValue)")
    }

    var unhandled: [String: Any?] = [:]
    if mode != .file {
      let timeout = Duration.seconds(options.channelTimeoutSeconds)
      let checks = FlipChecks(directory: dependencies.commlineDirectory(timeout: timeout))
      let verdict = try await checks.verdict(master: master, agent: name, to: mode)
      if let blocked = verdict.refusal { return refuse(blocked.code, blocked.message) }
      unhandled["commline"] = verdict.commlinePending
      let complaints = Complaints()
      unhandled["file"] = await AgentActivity.unhandledFileEntries(
        master: master, agent: name, timeout: timeout, complain: { complaints.add($0) })
      let summary =
        "file \(unhandled["file"].flatMap { $0 as? Int }.map(String.init) ?? "unknown\(complaints.suffix)"), commline \(verdict.commlinePending.map(String.init) ?? "unknown")"
      let answer = dependencies.terminal.ask(
        "Flip \(name) from \(agent.mode.rawValue) to \(mode.rawValue)? Unhandled: \(summary). [y/N] "
      )
      guard let answer, ["y", "yes"].contains(answer.lowercased()) else {
        return refuse("declined", "the flip was not confirmed", unhandled: unhandled)
      }
    }

    let new = try master.settingMode(mode, for: name)
    let timeout = Duration.seconds(options.channelTimeoutSeconds)
    let settingsDir = options.settingsDir
    let runner = dependencies.runner
    let warning = try await store.commit(new, entry: entry, basedOn: bytes) { agentName in
      let source = ScriptSettingsSource(directory: settingsDir, runner: runner, timeout: timeout)
      let printed: Data
      do {
        printed = try await source.run(agent: agentName)
      } catch {
        throw KitFailure(
          code: "readback_failed", message: "the view script of \(agentName) failed: \(error)")
      }
      let settings: AgentSettings
      do {
        settings = try AgentSettings.parse(printed)
      } catch {
        throw KitFailure(
          code: "readback_failed", message: "the view script printed a bad document: \(error)")
      }
      guard settings.mode == mode else {
        throw KitFailure(
          code: "readback_mismatch",
          message: "the view script shows \(settings.mode.rawValue), not \(mode.rawValue)")
      }
    }
    return KitRender.warning(
      flipped(
        name, from: agent.mode, to: mode, result: "flipped", unhandled: unhandled, readback: mode,
        bytes: store.currentBytes(), options), warning)
  }

  // MARK: - Output

  private static func flipped(
    _ name: String, from: Mode, to: Mode, result: String, unhandled: [String: Any?],
    readback: Mode?, bytes: Data?, _ options: KitArguments
  ) -> KitResult {
    if options.json {
      return KitRender.document([
        "agent": name, "from": from.rawValue, "to": to.rawValue, "result": result,
        "refusal": NSNull(), "unhandled": unhandledDocument(unhandled),
        "readback": readback.map { ["mode": $0.rawValue] as [String: Any] } ?? NSNull(),
        "master_sha256": FlipsLog.digest(bytes),
      ])
    }
    return KitRender.done(
      result == "unchanged"
        ? "\(name) is already \(to.rawValue)\n" : "\(name): \(from.rawValue) -> \(to.rawValue)\n")
  }

  private static func refusal(
    name: String, from: Mode, to: Mode, code: String, message: String,
    unhandled: [String: Any?], json: Bool
  ) -> KitResult {
    if json {
      return KitRender.document(
        [
          "agent": name, "from": from.rawValue, "to": to.rawValue, "result": "refused",
          "refusal": ["code": code, "message": message],
          "unhandled": unhandledDocument(unhandled), "readback": NSNull(),
          "master_sha256": NSNull(),
        ], status: .refused)
    }
    return KitResult(
      stdout: "", stderr: "\(code): \(message)\n", status: KitExit.refused.rawValue)
  }

  private static func unhandledDocument(_ values: [String: Any?]) -> [String: Any] {
    [
      "file": values["file"].flatMap { $0 } ?? NSNull(),
      "commline": values["commline"].flatMap { $0 } ?? NSNull(),
    ]
  }
}
