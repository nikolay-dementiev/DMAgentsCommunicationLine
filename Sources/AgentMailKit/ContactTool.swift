import AgentMailAdapters
import AgentMailDomain
import Foundation

/// `mail-settings contact add|remove <agent> <target>`: writes the address book across families.
///
/// A contact is one way. `add alice ann` lets alice write to ann; ann answers only when ann lists
/// alice too, so the tool says so. The service rule below the address book stays family-wide: a
/// family that has no owner rule towards the other one is still refused by the service.
enum ContactTool {
  static func run(_ options: KitArguments, dependencies: KitDependencies) async throws -> KitResult
  {
    let adding = options.positional[0] == "add"
    let name = options.positional[1]
    let target = options.positional[2]
    let store = MasterStore(
      directory: options.settingsDir, writer: dependencies.writer, clock: dependencies.clock)
    let log = FlipsLog(directory: options.settingsDir, clock: dependencies.clock)
    let (master, bytes) = try store.load()
    guard let agent = master.agents[name] else { throw KitUsage("no agent named \(name)") }
    guard let other = master.agents[target] else { throw KitUsage("no agent named \(target)") }
    let after = adding ? agent.contacts + [target] : agent.contacts.filter { $0 != target }
    let entry = FlipEntry(
      tool: KitTool.settings.rawValue, agent: name, family: agent.family,
      from: agent.contacts.isEmpty ? "none" : agent.contacts.joined(separator: ","),
      to: after.isEmpty ? "none" : after.joined(separator: ","))

    func refuse(_ code: String, _ message: String) -> KitResult {
      let failure = KitFailure(code: code, message: message)
      let missed = log.tryAppend(
        entry, result: "refused", failure: failure, before: bytes, after: bytes)
      let result: KitResult
      if options.json {
        result = KitRender.document(
          [
            "agent": name, "target": target, "result": "refused",
            "refusal": ["code": code, "message": message], "reciprocal": NSNull(),
          ], status: .refused)
      } else {
        result = KitResult(
          stdout: "", stderr: "\(code): \(message)\n", status: KitExit.refused.rawValue)
      }
      return KitRender.warning(result, missed)
    }

    guard dependencies.terminal.isInteractive else {
      return refuse("no_terminal", "this tool needs a terminal: run it yourself, not from a script")
    }
    let new: Data
    do {
      new =
        adding
        ? try master.addingContact(target, to: name)
        : try master.removingContact(target, from: name)
    } catch let error as MasterError {
      return refuse("contact_refused", "\(error)")
    }
    let settingsDir = options.settingsDir
    let runner = dependencies.runner
    let timeout = Duration.seconds(options.channelTimeoutSeconds)
    let warning = try await store.commit(new, entry: entry, basedOn: bytes) { agentName in
      let source = ScriptSettingsSource(directory: settingsDir, runner: runner, timeout: timeout)
      let settings: AgentSettings
      do {
        settings = try AgentSettings.parse(try await source.run(agent: agentName))
      } catch {
        throw KitFailure(
          code: "readback_failed", message: "the view script of \(agentName) failed: \(error)")
      }
      let shown = settings.peers.contains { $0.name == target && $0.family == other.family }
      guard shown == adding else {
        throw KitFailure(
          code: "readback_mismatch",
          message:
            "the view script of \(agentName) \(shown ? "still shows" : "does not show") \(target)")
      }
    }
    let reciprocal = other.contacts.contains(name)
    if options.json {
      return KitRender.warning(
        KitRender.document([
          "agent": name, "target": target, "result": adding ? "added" : "removed",
          "refusal": NSNull(), "reciprocal": reciprocal,
        ]), warning)
    }
    var text = "\(name): contact \(target) \(adding ? "added" : "removed")\n"
    if adding && !reciprocal {
      text +=
        "note: \(target) answers \(name) only if it lists \(name) too: run contact add \(target) \(name)\n"
    }
    return KitRender.warning(KitRender.done(text), warning)
  }
}
