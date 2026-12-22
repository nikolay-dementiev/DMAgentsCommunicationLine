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
  case commandFile(path: String, name: String, principal: String)
  case mailbox(String)
  case uninstall
}

/// What the run of a plan made and is still there, read from its records and from the machine.
struct UndoWork {
  private(set) var items: [UndoItem] = []
  /// What was to be taken back and will not be.
  private(set) var kept: [String] = []
  /// What always stays; listed, and no surprise.
  private(set) var stays: [String] = []
  private(set) var settingsFolder: String?

  private let undo: SetupUndo
  private let saved: SavedPlan
  private let journal: ApplyJournal.State
  private var principals: [(id: String, name: String, cut: Bool)] = []
  /// The agents are in the store and no service is there to ask for them.
  private var unreachable = false

  private var layout: HostLayout { HostLayout(home: undo.home) }

  /// `journal` is the state of a record the caller holds; without one it is read here.
  init(_ undo: SetupUndo, saved: SavedPlan, journal: ApplyJournal.State?) throws {
    self.undo = undo
    self.saved = saved
    self.journal = try journal ?? ApplyJournal.read(planSHA256: saved.sha256, home: undo.home)
    try blocks()
    try agents()
    try mail()
    try rights()
    for principal in principals {
      items.append(.principal(id: principal.id, name: principal.name, cut: principal.cut))
    }
    files()
    try install()
  }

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
      guard let intent = link.intents[path], undo.files.kind(of: path) != .absent else { continue }
      guard undo.files.kind(of: path) == .file else {
        kept.append("\(undo.clean(path)) (it is no longer a plain file)")
        continue
      }
      switch BlockRemoval.of(
        try undo.files.contents(of: path, limit: LinkTarget.limit), intent: intent,
        done: link.done.contains(path))
      {
      case .nothing: continue
      case .keep: kept.append("\(undo.clean(path)) (the mail section in it was edited)")
      case .delete: items.append(.block(intent, deletes: true))
      case .replace: items.append(.block(intent, deletes: false))
      }
    }
  }

  private func store() throws -> ApplyStoreSteps {
    ApplyStoreSteps(layout: layout, connect: undo.connect, token: try undo.ownerToken())
  }

  /// The principals this run made and that are still enabled.
  private mutating func agents() throws {
    let adds = begun(["agent", "add"])
    guard !adds.isEmpty else { return }
    guard serviceRuns else {
      if undo.files.kind(of: layout.databaseURL.path) != .absent {
        unreachable = true
        let names = adds.map { undo.clean(ApplyStoreSteps.value("--name", $0.arguments)) }
        kept.append(
          "the agents \(names.joined(separator: ", ")) and their rights (commline is not "
            + "installed; run commline install, then this again)")
      }
      return
    }
    let store = try store()
    for step in adds {
      let name = ApplyStoreSteps.value("--name", step.arguments)
      let enabled = try store.enabled(step.arguments)
      if let id = journal.made[step.id] {
        if enabled.contains(id) { principals.append((id, name, false)) }
      } else {
        principals += try store.leftovers(step.arguments).filter(enabled.contains).map {
          ($0, name, true)
        }
      }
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
        && (journal.done.contains($0.id) || journal.started.contains($0.id))
    }
    guard let folder = settingsFolder, !steps.isEmpty else { return }
    let present = try MasterAgents.names(in: folder, files: undo.files)
    for step in steps {
      let words = step.arguments
      let name = words.dropFirst().first ?? ""
      guard present.contains(name) else { continue }
      var arguments = ["remove-agent", name]
      for option in ["--family", "--state-dir", "--settings-dir"] {
        arguments += [option, ApplyStoreSteps.value(option, words)]
      }
      if ApplyStoreSteps.option("--principal", words) != nil {
        guard let id = principal(named: name) else {
          kept.append(
            "\(undo.clean(name)) in the mail settings (which principal it has is unknown)")
          continue
        }
        let store = ApplyStoreSteps.value("--store", words)
        arguments += [
          "--principal", id, "--token-file", "\(store)/agents/\(id).token", "--store", store,
        ]
      } else {
        for option in ["--mailbox", "--role"] {
          arguments += [option, ApplyStoreSteps.value(option, words)]
        }
      }
      items.append(.mail(name: name, arguments: arguments))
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
    let grants = begun(["grant", "add"])
    let rules = begun(["rule", "add"])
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
      guard let readerID = principal(named: reader),
        let targetID = family ?? principal(named: target)
      else { continue }
      guard !done || journal.added[step.id] == true else {
        kept.append(
          "\(undo.clean(reader)) reading \(undo.clean(target)) (the record does not say who added it)"
        )
        continue
      }
      for id in try store.grants(
        reader: readerID, kind: family == nil ? "principal" : "family", target: targetID)
      {
        items.append(.grant(id: id, reader: reader, target: target))
      }
    }
    for step in rules {
      let words = step.arguments
      guard words.count > 3, try store.holdsRule(from: words[2], to: words[3]) else { continue }
      if journal.added[step.id] == true {
        items.append(.rule(from: words[2], to: words[3]))
      } else if journal.added[step.id] == nil {
        kept.append(
          "the send rule \(undo.clean(words[2])) to \(undo.clean(words[3])); if it is yours no more: "
            + "commline rule remove \(undo.clean(words[2])) \(undo.clean(words[3]))")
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
      guard let id = principal(named: name), undo.files.kind(of: path) == .file else { continue }
      if unchanged(path, id) {
        items.append(.commandFile(path: path, name: name, principal: id))
      } else {
        kept.append("\(undo.clean(path)) (it was changed)")
      }
    }
    for step in saved.steps
    where step.arguments.contains("--create-mailbox")
      && (journal.done.contains(step.id) || journal.started.contains(step.id))
    {
      let path = ApplyStoreSteps.value("--mailbox", step.arguments)
      guard undo.files.kind(of: path) == .file else { continue }
      if Self.isEmpty(path) {
        items.append(.mailbox(path))
      } else {
        kept.append("\(undo.clean(path)) (it holds mail)")
      }
    }
  }

  /// As the run left it; without a recorded hash, as far as it still names the principal.
  private func unchanged(_ path: String, _ id: String) -> Bool {
    let data: Data
    do {
      data = try undo.files.contents(of: path, limit: LinkTarget.limit)
    } catch {
      return false
    }
    if let recorded = journal.after[path] { return PlanSteps.hex(data) == recorded }
    return data.range(of: Data(id.utf8)) != nil
  }

  static func isEmpty(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0 && info.st_size == 0
  }

  private mutating func install() throws {
    let installs = saved.steps.filter {
      $0.arguments.first == "install" && journal.done.contains($0.id)
    }
    // Only an install this run finished, over nothing that was there before it, is its own.
    guard let step = installs.first, step.writes.allSatisfy({ $0.before == nil }), !unreachable
    else { return }
    let mail = MailLayout(home: undo.home)
    guard serviceRuns || undo.files.kind(of: mail.manifestURL.path) != .absent else { return }
    var users: [String] = []
    if step.arguments.contains("--mail-only"), serviceRuns {
      users.append("commline was installed after it")
    }
    let ours = Set(principals.map(\.id))
    if serviceRuns, try store().enabledPrincipals().contains(where: { !ours.contains($0) }) {
      users.append("another agent is enabled")
    }
    let answers = try SetupAnswers.parse(saved.answers)
    let names = Set(answers.groups.flatMap { $0.agents.map(\.name) })
    if let settingsFolder,
      try MasterAgents.names(in: settingsFolder, files: undo.files).contains(where: {
        !names.contains($0)
      })
    {
      users.append("the mail settings hold another agent")
    }
    users += ProgramUsers(home: undo.home, files: undo.files)
      .naming(folders: answers.groups.flatMap { $0.agents.map(\.folder) })
      .map { "\(undo.clean($0)) names the programs" }
    if users.isEmpty {
      items.append(.uninstall)
    } else {
      kept.append("the commline programs (\(users.joined(separator: "; ")))")
    }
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
    var uninstall = false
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
      case .commandFile(let path, _, _): commands.append(screen.short(path))
      case .mailbox(let path): mailboxes.append(screen.short(path))
      case .uninstall: uninstall = true
      }
    }
    var lines: [String] = []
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
    if uninstall {
      lines.append(
        "Remove the commline programs and stop its service. The mail database and all mail stay on "
          + "this Mac.")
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
