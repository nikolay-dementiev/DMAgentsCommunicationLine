import AgentMailShared
import Foundation

/// `mail-settings apply`: the mail steps of a setup plan, on one question. It shows what it reads
/// from the master itself and not what the plan says about access. Each agent is added by
/// `add-agent`, with its refusals.
enum ApplyTool {
  static let valued: Set<String> = ["--plan", "--plan-sha256"]

  /// The person has answered for the whole list.
  struct Answered: Terminal {
    var isInteractive: Bool { true }
    func ask(_ question: String) -> String? { "y" }
  }

  static func run(_ options: KitArguments, dependencies: KitDependencies) async throws -> KitResult
  {
    guard let path = options.values["--plan"], let sha = options.values["--plan-sha256"],
      options.positional.isEmpty
    else { throw KitUsage("apply needs --plan <file> and --plan-sha256 <hash>") }
    do {
      let plan = try ApplyPlan.read(
        path: path, sha256: sha, settingsDir: options.settingsDir,
        binds: options.lists["--bind"] ?? [])
      let master = try load(options, dependencies: dependencies)
      guard plan.removals.isEmpty else {
        return try await ApplyRemoval.run(
          path, plan: plan, master: master, options: options, dependencies: dependencies)
      }
      let present = plan.adds.indices.filter { isThere(plan.adds[$0], in: master) }
      let pending = plan.adds.indices.filter { !present.contains($0) }
      let unchanged = present.map { plan.adds[$0].name }
      let initializes = plan.initializes && master == nil
      guard !pending.isEmpty || initializes else {
        return report(options, added: [], unchanged: unchanged)
      }
      try checkFiles(
        plan, pending: pending, started: !present.isEmpty, master: master, options: options)
      if master != nil {
        try await rehearse(plan, pending: pending, options: options, dependencies: dependencies)
      }
      guard dependencies.terminal.isInteractive else {
        throw KitFailure(
          code: "no_terminal", message: "this tool needs a terminal: run it yourself")
      }
      let question = screen(path, plan: plan, pending: pending, master: master, options: options)
      let shown = try masterBytes(options)
      let answer = dependencies.terminal.ask(question)?.lowercased()
      guard answer == "y" || answer == "yes" else {
        throw KitFailure(code: "declined", message: "not confirmed")
      }
      // What the person agreed to is what was on the screen, not what came while they read.
      guard try masterBytes(options) == shown else {
        throw KitFailure(code: "file_changed", message: "the master changed during the question")
      }
      try checkFiles(
        plan, pending: pending, started: !present.isEmpty, master: master, options: options)
      if initializes {
        let made = try InitTool.run(options, dependencies: dependencies)
        guard made.status == KitExit.done.rawValue else { return made }
      }
      return await add(
        plan, pending: pending, unchanged: unchanged, options: options, dependencies: dependencies)
    } catch let refusal as KitFailure {
      return KitRender.failure(
        code: refusal.code, message: refusal.message, json: options.json, status: .refused)
    }
  }

  // MARK: - Before the question

  static func load(_ options: KitArguments, dependencies: KitDependencies) throws
    -> MasterFile?
  {
    let store = MasterStore(
      directory: options.settingsDir, writer: dependencies.writer, clock: dependencies.clock)
    guard try NoFollow.exists(store.masterPath) else { return nil }
    return try store.load().file
  }

  static func masterBytes(_ options: KitArguments) throws -> Data? {
    let path = "\(options.settingsDir)/\(MasterStore.masterName)"
    return try NoFollow.exists(path) ? try NoFollow.readData(path) : nil
  }

  static func isThere(_ add: ApplyPlan.Add, in master: MasterFile?) -> Bool {
    guard let agent = master?.agents[add.name], agent.family == add.family,
      AgentOwnership.samePath(agent.stateDir, add.stateDir)
    else { return false }
    switch add.channel {
    case .file(let seat):
      guard agent.mode == .file, agent.commline == nil, let file = agent.file else { return false }
      return file.role == seat.role && AgentOwnership.samePath(file.mailbox, seat.mailbox)
    case .commline(let principal):
      return agent.mode == .commline && agent.file == nil
        && agent.commline?.principalID == principal.id
        && agent.commline?.tokenFile == principal.tokenFile
    }
  }

  /// Every file of a step still to run is as the plan saw it. After an earlier run of the same plan
  /// the master has moved on, and `add-agent` itself checks what it finds there.
  private static func checkFiles(
    _ plan: ApplyPlan, pending: [Int], started: Bool, master: MasterFile?, options: KitArguments
  ) throws {
    let empty = master.map(\.agents.isEmpty) ?? false
    for write in (pending.map(Int?.some) + [nil]).flatMap({ plan.writes[$0] ?? [] }) {
      if write.path.hasSuffix("/\(MasterStore.masterName)"), started || empty { continue }
      let now: String?
      do {
        now =
          try NoFollow.exists(write.path) ? ApplyPlan.hex(try NoFollow.readData(write.path)) : nil
      } catch {
        throw KitFailure(code: "file_changed", message: "\(write.path) cannot be read: \(error)")
      }
      if write.before == nil, let now, isLeftover(write.path, hash: now, plan, pending, options) {
        continue
      }
      guard now == write.before else {
        throw KitFailure(code: "file_changed", message: "\(write.path) is not as it was planned")
      }
    }
  }

  /// `add-agent` writes the mailbox and the script before the master, so a run that was cut off
  /// leaves an empty mailbox or this agent's own script behind.
  private static func isLeftover(
    _ path: String, hash: String, _ plan: ApplyPlan, _ pending: [Int], _ options: KitArguments
  ) -> Bool {
    pending.map { plan.adds[$0] }.contains { add in
      if case .file(let seat) = add.channel, seat.createsMailbox, path == seat.mailbox {
        return hash == ApplyPlan.hex(Data())
      }
      guard path.hasSuffix("/agents_settings_\(add.name).sh"),
        let script = try? ViewScript.text(agent: add.name)
      else { return false }
      return hash == ApplyPlan.hex(Data(script.utf8))
    }
  }

  /// A dry run of each agent whose mailbox is there, so that a refusal comes before any change.
  private static func rehearse(
    _ plan: ApplyPlan, pending: [Int], options: KitArguments, dependencies: KitDependencies
  ) async throws {
    let seats = pending.compactMap { plan.adds[$0].fileSeat }
    let created = Set(seats.filter(\.createsMailbox).map(\.mailbox))
    for add in pending.map({ plan.adds[$0] })
    where !(add.fileSeat.map { created.contains($0.mailbox) } ?? false) {
      let result = try await addAgent(
        add, extra: ["--dry-run"], options: options, dependencies: dependencies)
      if let refusal = refusal(of: result) { throw refusal }
    }
  }

  // MARK: - The run

  private static func addAgent(
    _ add: ApplyPlan.Add, extra: [String], options: KitArguments, dependencies: KitDependencies
  ) async throws -> KitResult {
    var answered = dependencies
    answered.terminal = Answered()
    var parsed = try KitArguments.parse(
      add.arguments + ["--json"] + extra, environment: options.home.map { ["HOME": $0] } ?? [:],
      valued: AddAgentTool.valued, boolean: AddAgentTool.boolean)
    parsed.channelTimeoutSeconds = options.channelTimeoutSeconds
    return try await AddAgentTool.run(parsed, dependencies: answered)
  }

  static func refusal(of result: KitResult) -> KitFailure? {
    guard result.status != KitExit.done.rawValue else { return nil }
    let document =
      (try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8))) as? [String: Any]
    let refusal = document?["refusal"] as? [String: String]
    return KitFailure(
      code: refusal?["code"] ?? "add_failed", message: refusal?["message"] ?? result.stderr)
  }

  private static func add(
    _ plan: ApplyPlan, pending: [Int], unchanged: [String], options: KitArguments,
    dependencies: KitDependencies
  ) async -> KitResult {
    var added: [String] = []
    for add in pending.map({ plan.adds[$0] }) {
      let failure: KitFailure?
      do {
        failure = refusal(
          of: try await addAgent(
            add, extra: [], options: options, dependencies: dependencies))
      } catch let thrown as KitFailure {
        failure = thrown
      } catch {
        failure = KitFailure(code: "add_failed", message: "\(error)")
      }
      if let failure {
        return report(
          options, added: added, unchanged: unchanged, failed: (add.name, failure))
      }
      added.append(add.name)
    }
    return report(options, added: added, unchanged: unchanged)
  }

  private static func report(
    _ options: KitArguments, added: [String], unchanged: [String],
    failed: (name: String, failure: KitFailure)? = nil
  ) -> KitResult {
    // Status 3 says nothing was changed. After the yes that cannot be promised, so it is 1.
    let status: KitExit = failed == nil ? .done : .failed
    let problem = failed.map { "\($0.failure.code): \($0.name): \($0.failure.message)\n" } ?? ""
    if options.json {
      var fields: [String: Any] = ["added": added, "unchanged": unchanged]
      if let failed { fields["failed"] = ["name": failed.name, "code": failed.failure.code] }
      return KitRender.document(fields, status: status)
    }
    let text =
      added.map { "added \($0)\n" }.joined() + unchanged.map { "unchanged \($0)\n" }.joined()
    return KitResult(stdout: text, stderr: problem, status: status.rawValue)
  }
}
