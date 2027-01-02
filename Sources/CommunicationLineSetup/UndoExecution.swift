import CommunicationLineInstall
import CommunicationLineWire
import Foundation

/// Does what the person agreed to. Each thing is looked at again before it is touched, so a run
/// that was cut off can be run again: what is gone already is done.
struct UndoExecution {
  private let undo: SetupUndo
  private let saved: SavedPlan
  private let work: UndoWork
  private let record: ApplyJournal

  init(_ undo: SetupUndo, saved: SavedPlan, work: UndoWork, record: ApplyJournal) {
    self.record = record
    self.undo = undo
    self.saved = saved
    self.work = work
  }

  /// What was to be taken back and was not.
  func run() throws -> [String] {
    var kept = work.kept
    for key in work.gone { try record.undone(key) }
    try hooks(&kept)
    try codex(&kept)
    try blocks(&kept)
    let still = try mail(&kept)
    try store(sparing: still, &kept)
    try files(sparing: still, &kept)
    return kept
  }

  private func taken(_ item: UndoItem) throws {
    guard let index = work.items.firstIndex(of: item) else { return }
    try record.undone(work.keys[index])
  }

  /// A rule that changed since the question is left; the link goes last, and only without them.
  private func codex(_ kept: inout [String]) throws {
    var linkStays = false
    for item in work.items {
      switch item {
      case .codexRule(let path):
        let recorded = try LinkJournal.read(
          planSHA256: saved.sha256, home: undo.home, kind: "codex")
        guard let intent = recorded.intents[path], undo.files.kind(of: path) == .file,
          try PlanSteps.hex(undo.files.contents(of: path, limit: LinkTarget.limit)) == intent.after
        else {
          kept.append("\(undo.clean(path)) (it was changed)")
          linkStays = true
          continue
        }
        try FileManager.default.removeItem(atPath: path)
        try taken(item)
      case .agentLink(let path) where !linkStays:
        try FileManager.default.removeItem(atPath: path)
        try taken(item)
      default:
        continue
      }
    }
  }

  /// Bindings first; an entry goes only while no binding of its client is left.
  private func hooks(_ kept: inout [String]) throws {
    let config = WakeBindings.url(home: undo.home).path
    let program = MailLayout(home: undo.home).binFolder.appendingPathComponent("mail-hook").path
    for item in work.items {
      guard case .unbind(let client, let folder, let name, let words) = item else { continue }
      guard undo.files.kind(of: program) == .file else {
        kept.append("the binding of \(undo.clean(name)) (\(undo.clean(program)) is not there)")
        continue
      }
      let status = try undo.runner.mailHook(
        ["unbind", "--config", config, "--client", client, "--folder", folder] + words)
      let line = WakeBindings.Line(client: client, folder: folder, name: name)
      if status != 0,
        try WakeBindings.read(home: undo.home, files: undo.files).lines.contains(line)
      {
        kept.append("the binding of \(undo.clean(name)) (mail-hook could not remove it)")
      } else {
        try taken(item)
      }
    }
    let written = try LinkJournal.read(planSHA256: saved.sha256, home: undo.home, kind: "hook")
    let journal = try LinkJournal.open(
      planSHA256: saved.sha256, home: undo.home, kind: "hook-undo")
    kept += try Temporaries.remove(journal.state, clean: undo.clean)
    kept += try Temporaries.remove(written, clean: undo.clean)
    for item in work.items {
      guard case .hook(let path, let added, _) = item, let intent = written.intents[path] else {
        continue
      }
      let bound = try WakeBindings.read(home: undo.home, files: undo.files).lines
      if bound.contains(where: { $0.client == added.client.rawValue }) {
        kept.append("the hook in \(undo.clean(path)) (a binding of its client is left)")
        continue
      }
      let current = try undo.files.contents(of: path, limit: LinkTarget.limit)
      let removal = HookRemoval.of(current, record: added, intent: intent)
      // A file that still runs the hook is not written down as taken back: it is named again.
      switch removal.action {
      case .nothing: if !removal.stillRuns { try taken(item) }
      case .delete:
        guard unlink(path) == 0 || errno == ENOENT else {
          throw ApplyIncomplete(reason: "\(undo.clean(path)) cannot be deleted")
        }
        try taken(item)
      case .replace(let rest):
        let temporary = ".commline-link-\(UUID().uuidString.prefix(8)).tmp"
        try journal.intend(
          .init(
            path: path, agent: intent.agent, added: Data(), before: PlanSteps.hex(current),
            after: PlanSteps.hex(rest), temporary: temporary))
        do {
          try undo.writer.write(rest, to: path, over: current, temporary: temporary)
          try journal.done(path)
          if !removal.stillRuns { try taken(item) }
        } catch PersonFileWriter.Failure.changed {
          kept.append("\(undo.clean(path)) (it changed while it was written; the hook may run)")
        }
      }
    }
  }

  private func blocks(_ kept: inout [String]) throws {
    let intents = work.items.compactMap { item in
      if case .block(let intent, _) = item { intent } else { nil }
    }
    let journal = try LinkJournal.open(planSHA256: saved.sha256, home: undo.home, kind: "undo")
    // A run that was cut off may have left the old bytes beside a file.
    kept += try Temporaries.remove(journal.state, clean: undo.clean)
    // So may a cut `setup link`; its record is put away with the rest.
    let linked = try LinkJournal.read(planSHA256: saved.sha256, home: undo.home)
    kept += try Temporaries.remove(linked, clean: undo.clean)
    for intent in intents {
      let path = intent.path
      let current = try undo.files.contents(of: path, limit: LinkTarget.limit)
      switch BlockRemoval.of(current, intent: intent, done: linked.done.contains(path)) {
      case .nothing: try record.undone("link:" + path)
      case .keep: kept.append("\(undo.clean(path)) (the mail section in it was edited)")
      case .delete:
        guard unlink(path) == 0 || errno == ENOENT else {
          throw ApplyIncomplete(reason: "\(undo.clean(path)) cannot be deleted")
        }
        try record.undone("link:" + path)
      case .replace(let rest):
        let temporary = ".commline-link-\(UUID().uuidString.prefix(8)).tmp"
        try journal.intend(
          .init(
            path: path, agent: intent.agent, added: Data(), before: PlanSteps.hex(current),
            after: PlanSteps.hex(rest), temporary: temporary))
        do {
          try undo.writer.write(rest, to: path, over: current, temporary: temporary)
          try journal.done(path)
          try record.undone("link:" + path)
        } catch PersonFileWriter.Failure.changed {
          kept.append("\(undo.clean(path)) (it changed while it was written)")
        }
      }
    }
  }

  /// Returns the agents that are still in the mail settings.
  private func mail(_ kept: inout [String]) throws -> Set<String> {
    let removals = work.items.compactMap { item in
      if case .mail(let name, let arguments) = item { (name, arguments) } else { nil }
    }
    guard !removals.isEmpty, let folder = work.settingsFolder else { return [] }
    let master = folder + "/agents_settings.json"
    let steps = removals.map { name, arguments -> [String: Any] in
      [
        "program": "mail-settings", "arguments": arguments,
        "writes": [
          ["path": master, "before": "absent"],
          ["path": "\(folder)/agents_settings_\(name).sh", "before": "absent"],
        ],
      ]
    }
    let data = try JSONSerialization.data(
      withJSONObject: ["version": 1, "steps": steps], options: [.sortedKeys])
    let file = ApplyJournal.url(saved.sha256, home: undo.home).deletingPathExtension()
      .appendingPathExtension("undo.plan.json")
    try PrivateCopy.write(data, to: file, clean: undo.clean)
    let status = try undo.runner.mailSettings(
      planFile: file.path, sha256: PlanSteps.hex(data), settingsFolder: folder, bindings: [])
    guard status == 0 else {
      throw ApplyIncomplete(
        reason: "mail-settings ended with status \(status); if it does not know the remove steps, "
          + "run commline install --mail-only\(undo.atHome); then run this again")
    }
    let present = try MasterAgents.names(in: folder, files: undo.files)
    for (name, arguments) in removals where !present.contains(name) {
      try taken(.mail(name: name, arguments: arguments))
    }
    let still = Set(removals.map(\.0)).intersection(present)
    for name in still.sorted() {
      kept.append(
        "\(undo.clean(name)) stays in the mail settings; see: mail-settings remove-agent "
          + undo.clean(name))
    }
    return still
  }

  private func store(sparing: Set<String>, _ kept: inout [String]) throws {
    let touches = work.items.contains { item in
      switch item {
      case .grant, .rule, .principal: true
      default: false
      }
    }
    guard touches else { return }
    let store = ApplyStoreSteps(
      layout: HostLayout(home: undo.home), connect: undo.connect, token: try undo.ownerToken())
    for item in work.items {
      switch item {
      case .grant(let id, let reader, let target):
        if sparing.contains(reader) {
          kept.append("\(undo.clean(reader)) still reads \(undo.clean(target))")
        } else {
          try store.revoke(id)
          try taken(item)
        }
      case .rule(let from, let to):
        try store.removeRule(from: from, to: to)
        try taken(item)
      case .principal(let id, let name, _):
        if sparing.contains(name) {
          kept.append("the agent \(undo.clean(name)) stays enabled")
        } else {
          try store.disable(id)
          try taken(item)
        }
      default: continue
      }
    }
  }

  private func files(sparing: Set<String>, _ kept: inout [String]) throws {
    for item in work.items {
      let path: String
      switch item {
      case .commandFile(let file, let name, _, let recorded):
        if sparing.contains(name) {
          kept.append("\(undo.clean(file)) (its agent stays)")
          continue
        }
        // Looked at again: the second question of the mail tool may have stood for long.
        guard UndoWork.unchanged(file, recorded: recorded, files: undo.files) else {
          kept.append("\(undo.clean(file)) (it was changed)")
          continue
        }
        path = file
      case .mailbox(let file):
        if undo.files.kind(of: file) == .file, !UndoWork.isEmpty(file) {
          kept.append("\(undo.clean(file)) (it holds mail)")
          continue
        }
        if let folder = work.settingsFolder,
          try MasterAgents.uses(file, in: folder, files: undo.files)
        {
          kept.append("\(undo.clean(file)) (an agent still uses it)")
          continue
        }
        path = file
      default: continue
      }
      guard unlink(path) == 0 || errno == ENOENT else {
        throw ApplyIncomplete(reason: "\(undo.clean(path)) cannot be deleted")
      }
      try taken(item)
    }
  }
}
