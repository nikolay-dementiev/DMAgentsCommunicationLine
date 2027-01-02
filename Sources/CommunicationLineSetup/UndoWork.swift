import CommunicationLineInstall
import CommunicationLineWire
import Foundation

/// One thing undo will take back.
enum UndoItem: Equatable {
  case block(LinkJournal.Intent, deletes: Bool)
  /// An agent in the mail settings, with the `remove-agent` words that name it as it was added.
  case mail(name: String, arguments: [String])
  case grant(id: Int64, reader: String, target: String)
  case rule(from: String, to: String)
  /// `cut` marks one of a step that did not finish.
  case principal(id: String, name: String, cut: Bool)
  case commandFile(path: String, name: String, principal: String, recorded: String)
  case mailbox(String)
  case unbind(client: String, folder: String, name: String, words: [String])
  case hook(path: String, record: HookRecord, deletes: Bool)
  /// A rules file of Codex as `setup link` wrote it.
  case codexRule(String)
  /// The link to `commline-agent`.
  case agentLink(String)
}

/// What the run of a plan made and is still there, read from its records and from the machine.
struct UndoWork {
  private(set) var items: [UndoItem] = []
  /// For each item the key under which the record says it was taken back.
  private(set) var keys: [String] = []
  /// Keys of what is not there any more: written down too, so that nobody's later one is taken.
  private(set) var gone: [String] = []
  /// What was to be taken back and will not be.
  private(set) var kept: [String] = []
  /// What always stays; listed, and no surprise.
  private(set) var stays: [String] = []
  private(set) var settingsFolder: String?

  private let undo: SetupUndo
  private let saved: SavedPlan
  private let journal: ApplyJournal.State
  private var principals: [(id: String, name: String, cut: Bool, key: String)] = []
  /// Agents of the plan that someone uses outside this run: nothing of theirs is taken back.
  private var spared: Set<String> = []

  private var layout: HostLayout { HostLayout(home: undo.home) }

  /// `journal` is the state of a record the caller holds; without one it is read here.
  init(_ undo: SetupUndo, saved: SavedPlan, journal: ApplyJournal.State?) throws {
    self.undo = undo
    self.saved = saved
    self.journal = try journal ?? ApplyJournal.read(planSHA256: saved.sha256, home: undo.home)
    try hooks()
    try codex()
    try blocks()
    try agents()
    try mail()
    try rights()
    for principal in principals where !spared.contains(principal.name) {
      add(.principal(id: principal.id, name: principal.name, cut: principal.cut), principal.key)
    }
    files()
    programs()
  }

  private mutating func add(_ item: UndoItem, _ key: String) {
    items.append(item)
    keys.append(key)
  }

  private func taken(_ key: String) -> Bool { journal.undone.contains(key) }

  /// The steps the run began, done or not.
  private func begun(_ first: [String]) -> [SavedPlan.Step] {
    saved.steps.filter {
      $0.arguments.starts(with: first)
        && (journal.done.contains($0.id) || journal.started.contains($0.id))
    }
  }

  private var serviceRuns: Bool {
    FileManager.default.fileExists(atPath: layout.manifestURL.path)
  }

  private mutating func blocks() throws {
    let link = try LinkJournal.read(planSHA256: saved.sha256, home: undo.home)
    for path in link.intents.keys.sorted() {
      let key = "link:" + path
      guard let intent = link.intents[path], !taken(key) else { continue }
      guard undo.files.kind(of: path) != .absent else {
        gone.append(key)
        continue
      }
      guard undo.files.kind(of: path) == .file else {
        kept.append("\(undo.clean(path)) (it is no longer a plain file)")
        continue
      }
      switch BlockRemoval.of(
        try undo.files.contents(of: path, limit: LinkTarget.limit), intent: intent,
        done: link.done.contains(path))
      {
      case .nothing: gone.append(key)
      case .keep: kept.append("\(undo.clean(path)) (the mail section in it was edited)")
      case .delete: add(.block(intent, deletes: true), key)
      case .replace: add(.block(intent, deletes: false), key)
      }
    }
  }

  /// The rules that are as they were written, and then the link, once no rule of ours needs it.
  private mutating func codex() throws {
    let record = try LinkJournal.read(planSHA256: saved.sha256, home: undo.home, kind: "codex")
    let link = layout.agentEntryLink.path
    var linkStays = false
    for (path, intent) in record.intents.sorted(by: { $0.key < $1.key }) where path != link {
      let key = "codex:" + path
      guard !taken(key) else { continue }
      switch undo.files.kind(of: path) {
      case .absent: gone.append(key)
      case .file
      where try PlanSteps.hex(undo.files.contents(of: path, limit: LinkTarget.limit))
        == intent.after:
        add(.codexRule(path), key)
      default:
        kept.append("\(undo.clean(path)) (it was changed)")
        linkStays = true
      }
    }
    let key = "codex:" + link
    guard let intent = record.intents[link], !taken(key) else { return }
    let program = String(decoding: intent.added, as: UTF8.self)
    switch undo.files.kind(of: link) {
    case .absent: gone.append(key)
    case .link
    where (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == program:
      if linkStays || otherRules(than: Set(record.intents.keys)) {
        stays.append("\(undo.clean(link)) (a rule of Codex still names it)")
      } else {
        add(.agentLink(link), key)
      }
    default: kept.append("\(undo.clean(link)) (it is not the link setup made)")
    }
  }

  /// Whether a rules file of setup is there that this plan did not write.
  private func otherRules(than ours: Set<String>) -> Bool {
    let folder = undo.home.appendingPathComponent(".codex/rules")
    // A folder that cannot be listed holds nothing that could be found to keep the link.
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    return names.contains {
      $0.hasPrefix("commline-") && $0.hasSuffix(".rules")
        && !ours.contains(folder.appendingPathComponent($0).path)
    }
  }

  /// The bindings first, then the entry of a client that no other binding needs.
  private mutating func hooks() throws {
    let record = try LinkJournal.read(planSHA256: saved.sha256, home: undo.home, kind: "hook")
    guard !record.intents.isEmpty else { return }
    let bound = try WakeBindings.read(home: undo.home, files: undo.files).lines
    var ours: [WakeBindings.Line] = []
    for (key, intent) in record.intents.sorted(by: { $0.key < $1.key })
    where key.hasPrefix("binding:") {
      let parts = key.dropFirst("binding:".count).split(
        separator: ":", maxSplits: 1, omittingEmptySubsequences: false
      ).map(String.init)
      guard parts.count == 2, !taken("hook" + key) else { continue }
      guard let words = (JSONSpans.value(intent.added) as? [String: Any])?["words"] as? [String]
      else {
        kept.append("a binding of \(undo.clean(intent.agent)) (its record cannot be read)")
        continue
      }
      // A run that did not finish the binding cannot say the line is its own.
      guard record.done.contains(key) else {
        if bound.contains(.init(client: parts[0], folder: parts[1], name: intent.agent)) {
          let command =
            [
              MailLayout(home: undo.home).binFolder.appendingPathComponent("mail-hook").path,
              "unbind", "--config", WakeBindings.url(home: undo.home).path, "--client", parts[0],
              "--folder", parts[1],
            ] + words
          kept.append(
            "the binding of \(undo.clean(intent.agent)) in \(undo.clean(parts[1])) (the run did "
              + "not finish it; if it is not used: "
              + undo.clean(command.map(HookLink.word).joined(separator: " ")) + ")")
        }
        continue
      }
      let line = WakeBindings.Line(client: parts[0], folder: parts[1], name: intent.agent)
      if bound.contains(line) {
        ours.append(line)
        add(
          .unbind(client: parts[0], folder: parts[1], name: intent.agent, words: words),
          "hook" + key)
      } else {
        gone.append("hook" + key)
      }
    }
    for (path, intent) in record.intents.sorted(by: { $0.key < $1.key })
    where !path.hasPrefix("binding:") {
      let key = "hook:" + path
      guard !taken(key) else { continue }
      guard let written = HookRecord(intent) else {
        kept.append("the hook in \(undo.clean(path)) (its record cannot be read; it may still run)")
        continue
      }
      guard undo.files.kind(of: path) != .absent else {
        gone.append(key)
        continue
      }
      guard undo.files.kind(of: path) == .file else {
        kept.append("\(undo.clean(path)) (it is no longer a plain file)")
        continue
      }
      if bound.contains(where: { $0.client == written.client.rawValue && !ours.contains($0) }) {
        kept.append(
          "the hook in \(undo.clean(path)) (another binding of \(written.client.rawValue) uses it)")
        continue
      }
      let removal = HookRemoval.of(
        try undo.files.contents(of: path, limit: LinkTarget.limit), record: written,
        intent: intent)
      if removal.stillRuns {
        kept.append("\(undo.clean(path)) (it still runs mail-hook, or cannot be read)")
      }
      switch removal.action {
      case .nothing: if !removal.stillRuns { gone.append(key) }
      case .delete: add(.hook(path: path, record: written, deletes: true), key)
      case .replace: add(.hook(path: path, record: written, deletes: false), key)
      }
    }
  }

  /// What a command of the client needs to reach the store of another home.
  private var atStore: String {
    guard undo.otherHome else { return "" }
    return undo.clean(
      " "
        + ShellLine.of([
          "--store", layout.storeFolder.path, "--token-file", layout.ownerTokenURL.path,
        ]))
  }

  private func store() throws -> ApplyStoreSteps {
    ApplyStoreSteps(layout: layout, connect: undo.connect, token: try undo.ownerToken())
  }

  /// The principals this run made and that are still enabled.
  private mutating func agents() throws {
    let adds = begun(["agent", "add"]).filter { !taken("agent:" + $0.id) }
    guard !adds.isEmpty else { return }
    guard serviceRuns else {
      if undo.files.kind(of: layout.databaseURL.path) != .absent {
        let names = adds.map { undo.clean(ApplyStoreSteps.value("--name", $0.arguments)) }
        kept.append(
          "the agents \(names.joined(separator: ", ")) and their rights (commline is not "
            + "installed; run commline install\(undo.atHome), then this again)")
      }
      return
    }
    let store = try store()
    for step in adds {
      let name = ApplyStoreSteps.value("--name", step.arguments)
      let enabled = try store.enabled(step.arguments)
      let key = "agent:" + step.id
      let found: [(id: String, cut: Bool)] =
        if let id = journal.made[step.id] {
          enabled.contains(id) ? [(id, false)] : []
        } else {
          try store.leftovers(step.arguments).filter(enabled.contains).map { ($0, true) }
        }
      if found.isEmpty { gone.append(key) }
      principals += found.map { ($0.id, name, $0.cut, key) }
    }
  }

  private mutating func mail() throws {
    // Known from the plan even when the run stopped before its mail steps.
    settingsFolder =
      saved.steps.first { $0.program == "mail-settings" }.flatMap {
        ApplyStoreSteps.option("--settings-dir", $0.arguments)
      } ?? undo.home.appendingPathComponent(".config/agent-mail").path
    let steps = saved.steps.filter {
      $0.program == "mail-settings" && $0.arguments.first == "add-agent"
    }
    guard let folder = settingsFolder, !steps.isEmpty else { return }
    let present = try MasterAgents.names(in: folder, files: undo.files)
    for step in steps {
      let words = step.arguments
      let name = words.dropFirst().first ?? ""
      let key = "mail:" + step.id
      let begun = journal.done.contains(step.id) || journal.started.contains(step.id)
      guard !taken(key) else { continue }
      guard present.contains(name) else {
        if begun { gone.append(key) }
        continue
      }
      var arguments = ["remove-agent", name]
      for option in ["--family", "--state-dir", "--settings-dir"] {
        arguments += [option, ApplyStoreSteps.value(option, words)]
      }
      // An entry is the run's when it holds the principal the run made, or when the step that
      // added a file agent ended: a mailbox and a role say nothing about who wrote them.
      var ours = begun
      if ApplyStoreSteps.option("--principal", words) != nil {
        if let id = principal(named: name) {
          let store = ApplyStoreSteps.value("--store", words)
          arguments += [
            "--principal", id, "--token-file", "\(store)/agents/\(id).token", "--store", store,
          ]
        } else {
          ours = false
        }
      } else {
        for option in ["--mailbox", "--role"] {
          arguments += [option, ApplyStoreSteps.value(option, words)]
        }
        ours = journal.done.contains(step.id)
      }
      if ours {
        add(.mail(name: name, arguments: arguments), key)
      } else {
        spared.insert(name)
        kept.append(
          "\(undo.clean(name)) in the mail settings, which this run did not finish putting there, "
            + "and its agent; if it is not used: mail-settings remove-agent \(undo.clean(name))")
      }
    }
    if undo.files.kind(of: folder + "/history") != .absent {
      stays.append("\(undo.clean(folder))/history (earlier copies of the mail settings)")
    }
  }

  private func principal(named name: String) -> String? {
    begun(["agent", "add"]).first { ApplyStoreSteps.value("--name", $0.arguments) == name }
      .flatMap { journal.made[$0.id] } ?? principals.first { $0.name == name }?.id
  }

  private mutating func rights() throws {
    let grants = begun(["grant", "add"]).filter { !taken("grant:" + $0.id) }
    let rules = begun(["rule", "add"]).filter { !taken("rule:" + $0.id) }
    guard !grants.isEmpty || !rules.isEmpty, serviceRuns else { return }
    let store = try store()
    for step in grants {
      let done = journal.done.contains(step.id)
      // One the run found there is not its own.
      if journal.added[step.id] == false { continue }
      let reader = Self.placeholder(ApplyStoreSteps.value("--reader-principal", step.arguments))
      let family = ApplyStoreSteps.option("--target-family", step.arguments)
      let target =
        family ?? Self.placeholder(ApplyStoreSteps.value("--target-principal", step.arguments))
      guard !spared.contains(reader), family != nil || !spared.contains(target),
        let readerID = principal(named: reader), let targetID = family ?? principal(named: target)
      else { continue }
      guard !done || journal.added[step.id] == true else {
        kept.append(
          "\(undo.clean(reader)) reading \(undo.clean(target)) (the record does not say who added it)"
        )
        continue
      }
      let held = try store.grants(
        reader: readerID, kind: family == nil ? "principal" : "family", target: targetID)
      if held.isEmpty { gone.append("grant:" + step.id) }
      for id in held { add(.grant(id: id, reader: reader, target: target), "grant:" + step.id) }
    }
    let ours = Set(principals.filter { !spared.contains($0.name) }.map(\.id))
    for step in rules {
      let words = step.arguments
      guard words.count > 3 else { continue }
      guard try store.holdsRule(from: words[2], to: words[3]) else {
        gone.append("rule:" + step.id)
        continue
      }
      if journal.added[step.id] == true {
        let others = try store.enabledPrincipals().contains {
          !ours.contains($0.id) && (words[2] == $0.family || words[3] == $0.family)
        }
        if others {
          kept.append(
            "the send rule \(undo.clean(words[2])) to \(undo.clean(words[3])) (other agents of "
              + "these groups use it)")
        } else {
          add(.rule(from: words[2], to: words[3]), "rule:" + step.id)
        }
      } else if journal.added[step.id] == nil {
        kept.append(
          "the send rule \(undo.clean(words[2])) to \(undo.clean(words[3])); if it is yours no more: "
            + "commline rule remove \(undo.clean(words[2])) \(undo.clean(words[3]))\(atStore)")
      }
    }
  }

  private static func placeholder(_ word: String) -> String {
    String(word.dropFirst("<principal:".count).dropLast())
  }

  /// Command files that name a principal of this run, and mailboxes it created.
  private mutating func files() {
    for step in begun(["agent", "add"])
    where ApplyStoreSteps.option("--client", step.arguments) != nil {
      let name = ApplyStoreSteps.value("--name", step.arguments)
      let path = AgentSetup.commandFile(named: name, in: layout).path
      let key = "command:" + step.id
      guard !taken(key), !spared.contains(name) else { continue }
      guard let id = principal(named: name) else {
        if undo.files.kind(of: path) != .absent {
          kept.append("\(undo.clean(path)) (which agent of the run it belonged to cannot be told)")
        }
        continue
      }
      switch undo.files.kind(of: path) {
      case .absent: gone.append(key)
      case .file:
        guard let recorded = journal.after[path] else {
          // Without the hash of what the run wrote, an edit cannot be told from it.
          kept.append(
            "\(undo.clean(path)) (the run did not finish writing it down; delete it yourself if "
              + "you added nothing to it)")
          continue
        }
        if Self.unchanged(path, recorded: recorded, files: undo.files) {
          add(.commandFile(path: path, name: name, principal: id, recorded: recorded), key)
        } else {
          kept.append("\(undo.clean(path)) (it was changed)")
        }
      default: kept.append("\(undo.clean(path)) (it is no longer a plain file)")
      }
    }
    for step in saved.steps where step.arguments.contains("--create-mailbox") {
      let path = ApplyStoreSteps.value("--mailbox", step.arguments)
      let name = step.arguments.dropFirst().first ?? ""
      let key = "mailbox:" + step.id
      let begun = journal.done.contains(step.id) || journal.started.contains(step.id)
      guard begun, !taken(key) else { continue }
      switch undo.files.kind(of: path) {
      case .absent: gone.append(key)
      case .file where !journal.done.contains(step.id) || spared.contains(name):
        kept.append(
          "\(undo.clean(path)) (the run did not finish adding its agent; delete it yourself if "
            + "nothing uses it)")
      case .file where !Self.isEmpty(path): kept.append("\(undo.clean(path)) (it holds mail)")
      case .file: add(.mailbox(path), key)
      default: kept.append("\(undo.clean(path)) (it is no longer a plain file)")
      }
    }
  }

  /// Undo never uninstalls: what else uses the programs cannot be told from a record.
  private mutating func programs() {
    let mail = MailLayout(home: undo.home)
    guard serviceRuns || undo.files.kind(of: mail.manifestURL.path) != .absent else { return }
    var line = "the commline programs; to remove them too: commline uninstall\(undo.atHome)"
    let users = stillUsing()
    if !users.isEmpty {
      line += " (still used by \(users.joined(separator: ", ")); removing them would break it)"
    }
    stays.append(line)
  }

  /// The client files and bindings that will still name the programs after this undo.
  private func stillUsing() -> [String] {
    var users: [String] = []
    var ours: [WakeBindings.Line] = []
    var removed: Set<String> = []
    for item in items {
      if case .unbind(let client, let folder, let name, _) = item {
        ours.append(.init(client: client, folder: folder, name: name))
      }
      if case .hook(let path, _, _) = item { removed.insert(path) }
    }
    do {
      if try WakeBindings.read(home: undo.home, files: undo.files).lines.contains(where: {
        !ours.contains($0)
      }) {
        users.append(undo.clean(WakeBindings.url(home: undo.home).path))
      }
    } catch {
      users.append(undo.clean(WakeBindings.url(home: undo.home).path))
    }
    let setup = HookSetup(home: undo.home, files: undo.files, moved: [])
    for client in HookClient.allCases {
      let path = setup.path(of: client)
      guard !removed.contains(path), undo.files.kind(of: path) == .file else { continue }
      do {
        let data = try undo.files.contents(of: path, limit: LinkTarget.limit)
        if HookEntries.named(in: data) { users.append(undo.clean(path)) }
      } catch {
        users.append(undo.clean(path))
      }
    }
    return users
  }

  /// As the run left it.
  static func unchanged(_ path: String, recorded: String, files: any FileProbe) -> Bool {
    do {
      return PlanSteps.hex(try files.contents(of: path, limit: LinkTarget.limit)) == recorded
    } catch {
      return false
    }
  }

  static func isEmpty(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0 && info.st_size == 0
  }

  // MARK: - The screen

  func lines(_ screen: UndoScreen) -> [String] {
    var cut: [String] = []
    var deleted: [String] = []
    var mail: [String] = []
    var reads: [String] = []
    var disabled: [String] = []
    var commands: [String] = []
    var mailboxes: [String] = []
    var hooked: [String] = []
    var unbound: [String] = []
    var codex: [String] = []
    for item in items {
      switch item {
      case .block(let intent, let deletes):
        if deletes {
          deleted.append(screen.short(intent.path))
        } else {
          cut.append(screen.short(intent.path))
        }
      case .mail(let name, _): mail.append(name)
      case .grant(_, let reader, let target):
        reads.append(
          "Stop \(screen.names([reader])) reading the mail of \(screen.names([target])).")
      case .rule(let from, let to):
        reads.append("Stop group \(screen.names([from])) sending to group \(screen.names([to])).")
      case .principal(let id, let name, let cut):
        if cut {
          reads.append(
            "Disable what the stopped run left of \(screen.names([name])) (principal \(screen.clean(id)))."
          )
        } else {
          disabled.append(name)
        }
      case .commandFile(let path, _, _, _): commands.append(screen.short(path))
      case .mailbox(let path): mailboxes.append(screen.short(path))
      case .unbind(_, _, let name, _): unbound.append(name)
      case .codexRule(let path), .agentLink(let path): codex.append(screen.short(path))
      case .hook(let path, _, let deletes):
        hooked.append((deletes ? "Delete " : "Remove the hook from ") + screen.short(path))
      }
    }
    var lines: [String] = []
    if !unbound.isEmpty {
      lines.append("Take \(screen.names(unbound)) out of the folder bindings in wake.json.")
    }
    if !hooked.isEmpty {
      lines.append(
        hooked.joined(separator: "; ") + ". A client session that is already open may keep the old "
          + "hook until it is started again.")
    }
    if !codex.isEmpty {
      lines.append("Delete what Codex was given: \(codex.joined(separator: ", ")).")
    }
    var sections: [String] = []
    if !cut.isEmpty {
      sections.append("Remove the mail section from \(cut.joined(separator: ", "))")
    }
    if !deleted.isEmpty {
      sections.append(
        (sections.isEmpty ? "Delete " : "delete ") + deleted.joined(separator: ", "))
    }
    if !sections.isEmpty { lines.append(sections.joined(separator: " and ") + ".") }
    if !mail.isEmpty {
      lines.append("Take \(screen.names(mail)) out of the mail settings (asked once more).")
    }
    lines += reads
    if !disabled.isEmpty {
      let word = disabled.count == 1 ? "agent" : "agents"
      lines.append(
        "Disable the \(word) \(screen.names(disabled)). The mail database and all mail stay on "
          + "this Mac.")
    }
    if !commands.isEmpty { lines.append("Delete \(commands.joined(separator: " and ")).") }
    if !mailboxes.isEmpty {
      lines.append("Delete the empty mailbox \(mailboxes.joined(separator: " and ")).")
    }
    return lines
  }
}

/// The names in the mail settings, read as they are on disk.
enum MasterAgents {
  /// Whether any entry of the settings names `path`.
  static func uses(_ path: String, in folder: String, files: any FileProbe) throws -> Bool {
    let master = folder + "/agents_settings.json"
    guard files.kind(of: master) != .absent else { return false }
    let document = try JSONSerialization.jsonObject(
      with: files.contents(of: master, limit: 8 << 20))
    func holds(_ value: Any) -> Bool {
      if let text = value as? String { return text == path }
      if let list = value as? [Any] { return list.contains(where: holds) }
      if let object = value as? [String: Any] { return object.values.contains(where: holds) }
      return false
    }
    return holds(document)
  }

  static func names(in folder: String, files: any FileProbe) throws -> Set<String> {
    let path = folder + "/agents_settings.json"
    guard files.kind(of: path) != .absent else { return [] }
    let data = try files.contents(of: path, limit: 8 << 20)
    guard let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let agents = document["agents"] as? [String: Any]
    else { throw ApplyRefused(code: "undo_refused", reason: "\(path) cannot be read as settings") }
    return Set(agents.keys)
  }
}
