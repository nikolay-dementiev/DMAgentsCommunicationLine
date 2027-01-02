import CommunicationLineInstall
import Foundation

/// The hook part of `setup link`: the binding of each agent that asks for it, then the entry in
/// the file of its client. The binding comes first: a hook without one does nothing, a hook
/// with another agent's would speak for it.
struct HookLink {
  struct Binding: Equatable {
    let agent: String
    let client: HookClient
    let folder: String
    /// The agent as `mail-hook bind` names it.
    let words: [String]

    var key: String { "binding:\(client.rawValue):\(folder)" }
  }

  struct ClientFile: Equatable {
    let client: HookClient
    let path: String
    let current: Data?
    let new: Data
    let added: [HookSetup.Added]
    let agents: [String]
  }

  struct Work: Equatable {
    var bindings: [Binding] = []
    var files: [ClientFile] = []

    var isEmpty: Bool { bindings.isEmpty && files.isEmpty }
  }

  let home: URL
  let files: any FileProbe
  let moved: Set<ClientID>
  let writer: any PersonFiles
  let runner: any HookRunner
  let clean: (String) -> String
  var atHome = ""

  private var setup: HookSetup {
    HookSetup(home: home, files: files, moved: moved, atHome: atHome)
  }

  private var config: String { WakeBindings.url(home: home).path }

  // MARK: - Before the question

  /// Every agent that asks, as it would be bound.
  /// With `printing`, nothing stands in the way of showing: an agent that setup has no entry for
  /// is left out, and `printed` names it.
  func all(_ saved: SavedPlan, principals: [String: String], printing: Bool = false) throws
    -> [Binding]
  {
    let answers = try SetupAnswers.parse(saved.answers)
    let asking = answers.groups.flatMap(\.agents).filter(\.hook)
    return try asking.compactMap { agent -> Binding? in
      if printing, HookSetup.client(agent.client) == nil { return nil }
      if !printing, let problem = setup.problem(of: agent, among: asking) {
        throw ApplyRefused(
          code: problem.code,
          reason: "\(clean(agent.name)): \(clean(problem.why)); \(clean(problem.wayOut))")
      }
      guard let client = HookSetup.client(agent.client) else {
        throw ApplyRefused(code: "hook_unsupported_client", reason: clean(agent.name))
      }
      guard printing || files.kind(of: agent.folder) == .folder else {
        throw ApplyRefused(
          code: "hook_folder_missing", reason: "\(clean(agent.folder)) is not a folder")
      }
      let folder = RealFolder.path(agent.folder)
      var words: [String]
      if let id = principals[agent.name] {
        let reach = Self.commlineReach(of: agent.name, principal: id, home: home)
        words =
          ["--name", agent.name]
          + [
            ("--store", "store"), ("--token-file", "token_file"), ("--commline", "binary"),
            // Without it `mail-hook` takes the home of the account, not the one that is set up.
            ("--state-dir", "state_dir"),
          ].flatMap { option, key in [option, reach[key] ?? ""] }
        let link = HostLayout(home: home).agentEntryLink.path
        if client == .codex, CodexLink.canName(link) { words += ["--agent-entry", link] }
      } else if let added = saved.steps.first(where: {
        $0.arguments.starts(with: ["add-agent", agent.name])
      }) {
        words = [
          "--as", agent.name, "--settings-dir",
          ApplyStoreSteps.value("--settings-dir", added.arguments), "--state-dir",
          ApplyStoreSteps.value("--state-dir", added.arguments),
        ]
      } else {
        throw ApplyRefused(
          code: "not_applied", reason: "no principal was recorded for \(clean(agent.name))")
      }
      return Binding(agent: agent.name, client: client, folder: folder, words: words)
    }
  }

  /// What the line of a commline agent has to name, by the names of `wake.json`.
  static func commlineReach(of name: String, principal: String, home: URL) -> [String: String] {
    let layout = HostLayout(home: home)
    return [
      "store": layout.storeFolder.path,
      "token_file": layout.storeFolder.appendingPathComponent("agents/\(principal).token").path,
      "binary": layout.clientBinary.path,
      "state_dir": home.appendingPathComponent(".local/state/agent-mail/hook-commline/\(name)")
        .path,
    ]
  }

  /// What is not there yet.
  func work(_ bindings: [Binding], planSHA256: String) throws -> Work {
    guard !bindings.isEmpty else { return Work() }
    let program = MailLayout(home: home).binFolder.appendingPathComponent("mail-hook").path
    guard files.kind(of: program) == .file else {
      throw ApplyRefused(code: "not_installed", reason: "\(clean(program)) is not there")
    }
    let bound = try WakeBindings.read(home: home, files: files).lines
    let record = try LinkJournal.read(planSHA256: planSHA256, home: home, kind: "hook")
    var work = Work()
    for binding in bindings {
      let there = bound.first {
        $0.client == binding.client.rawValue && $0.folder == binding.folder
      }
      if let there, there.name != binding.agent || !Self.same(there, as: binding) {
        throw ApplyRefused(
          code: "hook_bound",
          reason: "\(clean(binding.folder)) is bound to \(clean(there.name)) already; "
            + "unbind it first")
      }
      // A binding the record only meant to make is work still: binding it again succeeds.
      let unfinished =
        record.intents[binding.key] != nil && !record.done.contains(binding.key)
      // A line of an earlier release is bound again so that its wake text names the entry.
      // Only a line this plan made, and only one that differs in nothing else.
      let ours =
        record.intents[binding.key] != nil
        && there?.fields.values.allSatisfy(binding.words.contains) == true
      let lacksEntry =
        ours && binding.words.contains("--agent-entry") && there?.fields["agent_entry"] == nil
      if there == nil || unfinished || lacksEntry { work.bindings.append(binding) }
    }
    for client in HookClient.allCases {
      let agents = bindings.filter { $0.client == client }.map(\.agent)
      guard !agents.isEmpty else { continue }
      let path = setup.path(of: client)
      let current = try read(path)
      let change = try setup.change(for: client, current: current)
      if !change.added.isEmpty {
        work.files.append(
          .init(
            client: client, path: path, current: current, new: change.data, added: change.added,
            agents: agents))
      }
    }
    return work
  }

  /// Whether the line reaches the same mail: the same token file, or the same state folder.
  private static func same(_ line: WakeBindings.Line, as binding: Binding) -> Bool {
    guard let reached = line.reaches else { return true }
    return binding.words.contains(reached)
  }

  private func read(_ path: String) throws -> Data? {
    switch files.kind(of: path) {
    case .absent: return nil
    case .file: return try files.contents(of: path, limit: 1 << 20)
    default:
      throw ApplyRefused(
        code: "target_linked", reason: "\(clean(path)) is not a plain file; nothing was changed")
    }
  }

  // MARK: - The words

  func screen(_ work: Work, short: (String) -> String) throws -> [String] {
    guard !work.isEmpty else { return [] }
    var lines = ["A hook is a program your client runs by itself.", ""]
    for file in work.files {
      let kind = file.current == nil ? "new    " : "change "
      let who = file.agents.map { "\"\(clean($0))\"" }.joined(separator: ", ")
      lines.append(
        "  \(kind) \(short(file.path))   (runs mail-hook when a turn of \(who) ends)")
      lines += try shown(file.client, events: file.added.map(\.event))
      if file.client == .codex {
        lines.append("      Codex runs it only after you trust it with /hooks.")
      }
    }
    if !work.bindings.isEmpty {
      let kind = files.kind(of: config) == .absent ? "new    " : "change "
      lines.append("  \(kind) \(short(config))   (which folder is which agent)")
      lines += work.bindings.map {
        "      \(clean($0.agent)) (\($0.client.rawValue)) in \(clean($0.folder))"
      }
    }
    lines += [
      "", "A client session that is already open may keep the old hook until it is started again.",
      "Not checked: settings a server pushes, and Codex's requirements.toml.",
    ]
    return lines
  }

  /// For `--print`: every entry and every binding, for the person to add.
  func printed(_ bindings: [Binding], saved: SavedPlan) throws -> [String] {
    var lines: [String] = []
    for agent in try SetupAnswers.parse(saved.answers).groups.flatMap(\.agents)
    where agent.hook && HookSetup.client(agent.client) == nil {
      lines.append(
        "\(clean(agent.name)): setup has no entry for \(agent.client.rawValue); see "
          + "docs/agent-mail/hooks.md")
    }
    for client in HookClient.allCases where bindings.contains(where: { $0.client == client }) {
      do {
        let events = try HookEntries.of(client, home: home.path).map(\.event)
        lines.append(clean(setup.path(of: client)))
        lines += try shown(client, events: events)
      } catch HookEntries.Refusal.homeNotQuotable {
        lines.append(
          "\(client.rawValue): no entry is printed, the home cannot be put into a command line")
      }
      lines.append("")
    }
    let program = MailLayout(home: home).binFolder.appendingPathComponent("mail-hook").path
    for binding in bindings {
      let words = ([program] + arguments("bind", binding)).map(Self.word)
      lines.append(clean(words.joined(separator: " ")))
    }
    return lines
  }

  /// One shell word.
  static func word(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "'", with: "'\\''", options: .literal) + "'"
  }

  private func shown(_ client: HookClient, events: [String]) throws -> [String] {
    try HookEntries.of(client, home: home.path).filter { events.contains($0.event) }.map {
      "      \($0.event): " + clean(String(decoding: $0.entry, as: UTF8.self))
    }
  }

  private func arguments(_ command: String, _ binding: Binding) -> [String] {
    [command, "--config", config, "--client", binding.client.rawValue, "--folder", binding.folder]
      + binding.words
  }

  // MARK: - The run

  /// What a cut run left beside a file goes; a file that holds what that run wrote is done.
  /// Any other state is no obstacle: the entries are recognised by their value.
  func finishEarlierRun(planSHA256: String) throws {
    let url = LinkJournal.url(planSHA256, home: home, kind: "hook")
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    let journal = try open(planSHA256)
    try Temporaries.require(try Temporaries.remove(journal.state, clean: clean))
    for (path, intent) in journal.state.intents
    where !journal.state.done.contains(path) && !path.hasPrefix("binding:") {
      if try read(path).map(PlanSteps.hex) == intent.after { try journal.done(path) }
    }
  }

  private func open(_ planSHA256: String) throws -> LinkJournal {
    do {
      return try LinkJournal.open(planSHA256: planSHA256, home: home, kind: "hook")
    } catch {
      throw ApplyRefused(code: "record_unusable", reason: "the record of the hooks: \(error)")
    }
  }

  /// Returns the files written.
  func write(_ work: Work, planSHA256: String) throws -> [String] {
    guard !work.isEmpty else { return [] }
    let journal = try open(planSHA256)
    for binding in work.bindings {
      let record = try JSONSerialization.data(
        withJSONObject: ["words": binding.words], options: [.sortedKeys])
      try journal.intend(
        .init(
          path: binding.key, agent: binding.agent, added: record, before: "absent",
          after: "absent", temporary: ""))
      let status = try runner.mailHook(arguments("bind", binding))
      guard status == 0 else {
        throw ApplyIncomplete(
          reason:
            "mail-hook did not bind \(clean(binding.agent)) (status \(status)); run it again, and "
            + "unbind the folder first if mail-hook says it is bound already")
      }
      try journal.done(binding.key)
    }
    for file in work.files { try add(file, journal: journal) }
    return work.files.map(\.path) + (work.bindings.isEmpty ? [] : [config])
  }

  private func add(_ file: ClientFile, journal: LinkJournal) throws {
    let earlier = journal.state.intents[file.path].flatMap(HookRecord.init)
    // What an earlier run of this plan added stays in the record.
    let added =
      (earlier?.added ?? []).filter { old in !file.added.contains { $0.event == old.event } }
      + file.added
    // The file counts as made by setup only while nobody else has written to it since.
    let untouched =
      file.current.map(PlanSteps.hex) == journal.state.intents[file.path]?.after
    let record = HookRecord(
      client: file.client,
      created: file.current == nil || (untouched && earlier?.created == true), added: added)
    let temporary = ".commline-link-\(UUID().uuidString.prefix(8)).tmp"
    try journal.intend(
      .init(
        path: file.path, agent: file.client.rawValue, added: try record.data(),
        before: file.current.map(PlanSteps.hex) ?? "absent", after: PlanSteps.hex(file.new),
        temporary: temporary))
    try FileManager.default.createDirectory(
      atPath: (file.path as NSString).deletingLastPathComponent,
      withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    do {
      try writer.write(file.new, to: file.path, over: file.current, temporary: temporary)
    } catch PersonFileWriter.Failure.changed {
      throw ApplyIncomplete(
        reason: "\(clean(file.path)) changed before it was written; run it again")
    }
    try journal.done(file.path)
  }
}

/// What the record of a client file says was put into it.
struct HookRecord: Equatable {
  let client: HookClient
  /// The file was not there before.
  let created: Bool
  let added: [HookSetup.Added]

  init(client: HookClient, created: Bool, added: [HookSetup.Added]) {
    self.client = client
    self.created = created
    self.added = added
  }

  init?(_ intent: LinkJournal.Intent) {
    guard let object = JSONSpans.value(intent.added) as? [String: Any],
      let client = (object["client"] as? String).flatMap(HookClient.init),
      let created = object["created"] as? Bool, let list = object["added"] as? [[String: Any]]
    else { return nil }
    var added: [HookSetup.Added] = []
    for item in list {
      guard let event = item["event"] as? String, let made = item["made"] as? [String],
        let entry = item["entry"] as? String
      else { return nil }
      added.append(
        .init(event: event, made: made.compactMap(HookFile.Container.init), entry: Data(entry.utf8))
      )
    }
    self.init(client: client, created: created, added: added)
  }

  func data() throws -> Data {
    try JSONSerialization.data(
      withJSONObject: [
        "client": client.rawValue, "created": created,
        "added": added.map {
          [
            "event": $0.event, "made": $0.made.map(\.rawValue),
            "entry": String(decoding: $0.entry, as: UTF8.self),
          ] as [String: Any]
        },
      ] as [String: Any], options: [.sortedKeys])
  }
}
