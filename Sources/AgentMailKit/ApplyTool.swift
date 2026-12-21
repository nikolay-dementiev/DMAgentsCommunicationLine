import AgentMailShared
import Foundation

/// `mail-settings apply`: the mail steps of a setup plan, on one question. It shows what it reads
/// from the master itself and not what the plan says about access. Each agent is added by
/// `add-agent`, with its refusals.
enum ApplyTool {
  static let valued: Set<String> = ["--plan", "--plan-sha256"]

  /// The person has answered for the whole list.
  private struct Answered: Terminal {
    var isInteractive: Bool { true }
    func ask(_ question: String) -> String? { "y" }
  }

  static func run(_ options: KitArguments, dependencies: KitDependencies) async throws -> KitResult
  {
    guard let path = options.values["--plan"], let sha = options.values["--plan-sha256"],
      options.positional.isEmpty
    else { throw KitUsage("apply needs --plan <file> and --plan-sha256 <hash>") }
    do {
      let plan = try ApplyPlan.read(path: path, sha256: sha, settingsDir: options.settingsDir)
      let master = try load(options, dependencies: dependencies)
      let present = plan.adds.indices.filter { isThere(plan.adds[$0], in: master) }
      let pending = plan.adds.indices.filter { !present.contains($0) }
      let unchanged = present.map { plan.adds[$0].name }
      let initializes = plan.initializes && master == nil
      guard !pending.isEmpty || initializes else {
        return report(options, added: [], unchanged: unchanged)
      }
      try checkFiles(plan, pending: pending, started: !present.isEmpty, master: master)
      if master != nil {
        try await rehearse(plan, pending: pending, options: options, dependencies: dependencies)
      }
      guard dependencies.terminal.isInteractive else {
        throw KitFailure(
          code: "no_terminal", message: "this tool needs a terminal: run it yourself")
      }
      let question = screen(path, plan: plan, pending: pending, master: master, options: options)
      let answer = dependencies.terminal.ask(question)?.lowercased()
      guard answer == "y" || answer == "yes" else {
        throw KitFailure(code: "declined", message: "not confirmed")
      }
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

  private static func load(_ options: KitArguments, dependencies: KitDependencies) throws
    -> MasterFile?
  {
    let store = MasterStore(
      directory: options.settingsDir, writer: dependencies.writer, clock: dependencies.clock)
    guard try NoFollow.exists(store.masterPath) else { return nil }
    return try store.load().file
  }

  private static func isThere(_ add: ApplyPlan.Add, in master: MasterFile?) -> Bool {
    guard let agent = master?.agents[add.name], let file = agent.file else { return false }
    return agent.family == add.family && file.role == add.role
      && AgentOwnership.samePath(file.mailbox, add.mailbox)
  }

  /// Every file of a step still to run is as the plan saw it. After an earlier run of the same plan
  /// the master has moved on, and `add-agent` itself checks what it finds there.
  private static func checkFiles(
    _ plan: ApplyPlan, pending: [Int], started: Bool, master: MasterFile?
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
      guard now == write.before else {
        throw KitFailure(code: "file_changed", message: "\(write.path) is not as it was planned")
      }
    }
  }

  /// A dry run of each agent whose mailbox is there, so that a refusal comes before any change.
  private static func rehearse(
    _ plan: ApplyPlan, pending: [Int], options: KitArguments, dependencies: KitDependencies
  ) async throws {
    let created = Set(pending.filter { plan.adds[$0].createsMailbox }.map { plan.adds[$0].mailbox })
    for add in pending.map({ plan.adds[$0] }) where !created.contains(add.mailbox) {
      let result = try await addAgent(
        add, extra: ["--dry-run"], options: options, dependencies: dependencies)
      if let refusal = refusal(of: result) { throw refusal }
    }
  }

  private static func screen(
    _ path: String, plan: ApplyPlan, pending: [Int], master: MasterFile?, options: KitArguments
  ) -> String {
    var lines = ["Plan \(path)", "Agents to add to the mail settings (\(options.settingsDir)):"]
    for add in pending.map({ plan.adds[$0] }) {
      let there = (master?.agents.values ?? [:].values).filter { agent in
        agent.file.map { AgentOwnership.samePath($0.mailbox, add.mailbox) } ?? false
      }.map(\.name)
      let coming = pending.map { plan.adds[$0] }.filter {
        $0.name != add.name && AgentOwnership.samePath($0.mailbox, add.mailbox)
      }.map(\.name)
      let readers = Set(there + coming).subtracting([add.name]).sorted()
      lines.append(
        "  \(add.name) (family \(add.family)): mailbox \(add.mailbox), role \(add.role); "
          + (readers.isEmpty
            ? "no one else reads the file"
            : "the file is also read by: \(readers.joined(separator: ", "))"))
      if add.createsMailbox { lines.append("    new file: \(add.mailbox)") }
    }
    return lines.joined(separator: "\n") + "\nAdd them? [y/N] "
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

  private static func refusal(of result: KitResult) -> KitFailure? {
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
    // Status 3 says nothing was changed, so a failure after an addition is status 1.
    let status: KitExit = failed == nil ? .done : added.isEmpty ? .refused : .failed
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
