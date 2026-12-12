import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import Foundation

/// `mail-settings mark-facade <agent> [--begin]`: records that the facade really runs for an
/// agent, so that `mail-flip` may send its mail to commline.
///
/// The marking has two steps. `--begin` records the instant `reference_ms`. The owner then runs
/// `agent-mail status` for the agent. The second call accepts only a `status_run` event that the
/// facade wrote after the reference and that says the settings came from the view script.
enum MarkFacade {
  static func run(_ options: KitArguments, dependencies: KitDependencies) async throws -> KitResult
  {
    let name = options.positional[0]
    let begin = options.flags.contains("--begin")
    let store = MasterStore(
      directory: options.settingsDir, writer: dependencies.writer, clock: dependencies.clock)
    let log = FlipsLog(directory: options.settingsDir, clock: dependencies.clock)
    let (master, bytes) = try store.load()
    guard let agent = master.agents[name] else { throw KitUsage("no agent named \(name)") }
    let previous = agent.facade
    let entry = FlipEntry(
      tool: KitTool.settings.rawValue, agent: name, family: agent.family,
      from: previous?.verifiedMs != nil
        ? "marked" : (previous?.referenceMs != nil ? "marking" : "unmarked"),
      to: begin ? "marking" : "marked")

    func refuse(_ code: String, _ message: String) -> KitResult {
      let failure = KitFailure(code: code, message: message)
      let missed = log.tryAppend(
        entry, result: "refused", failure: failure, before: bytes, after: bytes)
      return KitRender.warning(refusalResult(code, message), missed)
    }

    func refusalResult(_ code: String, _ message: String) -> KitResult {
      if options.json {
        return KitRender.document(
          [
            "agent": name, "result": "refused", "refusal": ["code": code, "message": message],
            "reference_ms": NSNull(), "verified_ms": NSNull(),
          ], status: .refused)
      }
      return KitResult(
        stdout: "", stderr: "\(code): \(message)\n", status: KitExit.refused.rawValue)
    }

    guard dependencies.terminal.isInteractive else {
      return refuse("no_terminal", "this tool needs a terminal: run it yourself, not from a script")
    }
    let now = Int(dependencies.clock.nowMs())
    let new: Data
    var reference = previous?.referenceMs
    var verified: Int?
    if begin {
      reference = now
      new = try master.settingFacade(referenceMs: now, verifiedMs: nil, for: name)
    } else {
      guard let started = previous?.referenceMs else {
        return refuse("marking_not_started", "run mark-facade \(name) --begin first")
      }
      guard Self.hasProof(agent: agent, after: started) else {
        return refuse(
          "no_facade_proof",
          "no status run of agent-mail after the begin: run `agent-mail --as \(name) status` and try again"
        )
      }
      let answer = dependencies.terminal.ask("Mark the facade of \(name) as verified? [y/N] ")
      guard let answer, ["y", "yes"].contains(answer.lowercased()) else {
        return refuse("declined", "the marking was not confirmed")
      }
      verified = max(now, started)
      new = try master.settingFacade(referenceMs: started, verifiedMs: verified, for: name)
    }
    let settingsDir = options.settingsDir
    let runner = dependencies.runner
    let timeout = Duration.seconds(options.channelTimeoutSeconds)
    let warning = try await store.commit(new, entry: entry, basedOn: bytes) { agentName in
      let source = ScriptSettingsSource(directory: settingsDir, runner: runner, timeout: timeout)
      do {
        _ = try AgentSettings.parse(try await source.run(agent: agentName))
      } catch {
        throw KitFailure(
          code: "readback_failed", message: "the view script of \(agentName) failed: \(error)")
      }
    }
    if options.json {
      return KitRender.warning(
        KitRender.document([
          "agent": name, "result": begin ? "begun" : "verified", "refusal": NSNull(),
          "reference_ms": reference ?? NSNull(), "verified_ms": verified ?? NSNull(),
        ]), warning)
    }
    return KitRender.warning(
      KitRender.done(begin ? "\(name): marking begun\n" : "\(name): facade verified\n"), warning)
  }

  /// A `status_run` event after `reference` whose settings came from the view script. Lines that
  /// cannot be read are skipped; a log behind a link is not read at all.
  static func hasProof(agent: MasterFile.Agent, after reference: Int) -> Bool {
    guard let text = try? NoFollow.readString("\(agent.stateDir)/events.jsonl") else {
      return false
    }
    for line in text.split(separator: "\n") {
      guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)),
        let event = object as? [String: Any],
        event["kind"] as? String == "status_run", let at = event["at_ms"] as? Int, at > reference,
        let detail = event["detail"] as? String, detail.hasSuffix("source=script")
      else { continue }
      return true
    }
    return false
  }
}
