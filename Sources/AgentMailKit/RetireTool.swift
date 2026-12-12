import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import Foundation

/// `mail-retire <family>`: the family stops using its file mailbox, which stays as the archive.
enum RetireTool {
  static func run(
    _ arguments: [String], environment: [String: String], dependencies: KitDependencies
  ) async throws -> KitResult {
    let options = try KitArguments.parse(arguments, environment: environment)
    guard options.positional.count == 1 else { throw KitUsage("expected <family>") }
    let family = options.positional[0]
    let store = MasterStore(
      directory: options.settingsDir, writer: dependencies.writer, clock: dependencies.clock)
    let log = FlipsLog(directory: options.settingsDir, clock: dependencies.clock)
    let (master, bytes) = try store.load()
    guard master.families[family] != nil else { throw KitUsage("no family named \(family)") }
    let members = master.agents.values.filter { $0.family == family }.sorted { $0.name < $1.name }
    let entry = FlipEntry(
      tool: KitTool.retire.rawValue, agent: nil, family: family, from: "file-channels",
      to: "retired")

    func refuse(_ list: [RetireRefusal]) -> KitResult {
      let failure = KitFailure(
        code: list.map(\.code).joined(separator: ","),
        message: list.map(\.detail).joined(separator: "; "))
      let missed = log.tryAppend(
        entry, result: "refused", failure: failure, before: bytes, after: bytes)
      return KitRender.warning(refusalResult(list), missed)
    }

    func refusalResult(_ list: [RetireRefusal]) -> KitResult {
      if options.json {
        return KitRender.document(
          [
            "family": family, "result": "refused", "agents_changed": [String](),
            "refusals": list.map {
              ["code": $0.code, "agent": $0.agent as Any? ?? NSNull(), "detail": $0.detail]
                as [String: Any]
            },
          ], status: .refused)
      }
      let lines = list.map { "\($0.code): \($0.detail)\n" }.joined()
      return KitResult(stdout: "", stderr: lines, status: KitExit.refused.rawValue)
    }

    guard dependencies.terminal.isInteractive else {
      return refuse([
        RetireRefusal(
          code: "no_terminal", agent: nil,
          detail: "this tool needs a terminal: run it yourself, not from a script")
      ])
    }
    if master.families[family]?.retired == true {
      return refuse([
        RetireRefusal(code: "already_retired", agent: nil, detail: "\(family) is already retired")
      ])
    }
    let timeout = Duration.seconds(options.channelTimeoutSeconds)
    func checks() async throws -> [RetireRefusal] {
      try await RetireChecks(
        runner: dependencies.runner, timeout: timeout, nowMs: Int(dependencies.clock.nowMs())
      ).refusals(master: master, family: family)
    }
    let list = try await checks()
    if !list.isEmpty { return refuse(list) }

    let answer = dependencies.terminal.ask("Retire \(family)? Type the family name to confirm: ")
    guard answer == family else {
      return refuse([
        RetireRefusal(code: "declined", agent: nil, detail: "the family name was not typed")
      ])
    }

    // The question can stay open for a long time: mail may have arrived in the meantime.
    let changed = try await checks()
    if !changed.isEmpty { return refuse(changed) }

    let settingsDir = options.settingsDir
    let runner = dependencies.runner
    let names = members.map(\.name)
    let warning = try await store.commit(
      try master.retiringFamily(family), entry: entry, basedOn: bytes
    ) { _ in
      let source = ScriptSettingsSource(directory: settingsDir, runner: runner, timeout: timeout)
      for name in names {
        let settings: AgentSettings
        do {
          settings = try AgentSettings.parse(try await source.run(agent: name))
        } catch {
          throw KitFailure(
            code: "readback_failed", message: "the view script of \(name) failed: \(error)")
        }
        guard settings.file == nil, settings.mode == .commline else {
          throw KitFailure(
            code: "readback_mismatch",
            message: "the view script of \(name) still shows a file channel or another mode")
        }
      }
    }
    let after = store.currentBytes()
    var missed: [String] = []
    for member in members {
      let perAgent = FlipEntry(
        tool: KitTool.retire.rawValue, agent: member.name, family: family,
        from: member.mode.rawValue, to: "retired")
      if let problem = log.tryAppend(
        perAgent, result: "ok", failure: nil, before: bytes, after: after)
      {
        missed.append("\(member.name): \(problem)")
      }
    }
    let logWarning = ([warning] + missed.map { Optional($0) }).compactMap { $0 }
      .joined(separator: "; ")
    if options.json {
      return KitRender.warning(
        KitRender.document([
          "family": family, "result": "retired", "agents_changed": names,
          "refusals": [[String: Any]](),
        ]), logWarning.isEmpty ? nil : logWarning)
    }
    return KitRender.warning(
      KitRender.done("\(family): retired; the file mailbox stays as the archive\n"),
      logWarning.isEmpty ? nil : logWarning)
  }
}
