import CommunicationLineInstall
import Foundation

/// Writes a file of the person.
public protocol PersonFiles: Sendable {
  func write(_ data: Data, to path: String, over expected: Data?, temporary: String) throws
}

extension PersonFileWriter: PersonFiles {}

/// Runs `mail-hook` with `arguments` and returns its exit status.
public protocol HookRunner {
  func mailHook(_ arguments: [String]) throws -> Int32
}

/// Adds the mail section to the instruction files a plan names, after one question.
public struct SetupLink {
  public enum Outcome: Equatable, Sendable {
    case linked([String])
    case alreadyLinked
    /// The text to paste, one line each.
    case printed([String])
  }

  private let home: URL
  private let otherHome: Bool
  private var atHome: String { clean(ShellLine.home(otherHome ? home : nil)) }
  private let prompt: any ConsentPrompt
  private let writer: any PersonFiles
  private let target: LinkTarget
  private let hooks: (any HookRunner)?
  private let moved: Set<ClientID>
  private let clean: (String) -> String

  public init(
    home: URL, otherHome: Bool = false, prompt: any ConsentPrompt,
    writer: any PersonFiles = PersonFileWriter(), target: LinkTarget,
    hooks: (any HookRunner)? = nil, moved: Set<ClientID> = [],
    clean: @escaping (String) -> String
  ) {
    self.home = home.standardizedFileURL
    self.otherHome = otherHome
    self.prompt = prompt
    self.writer = writer
    self.target = target
    self.hooks = hooks
    self.moved = moved
    self.clean = clean
  }

  private struct Section {
    let link: SetupPlan.Link
    let block: String
    /// What an earlier release wrote for the same agent: replaced where this plan recorded it.
    var earlier: String? = nil
    /// Another section that says the same and is left as it is.
    var accepted: String? = nil
  }

  private struct Reading {
    let section: Section
    let data: Data?
    let state: MailBlock.State
    /// The section in the file that the one to write takes the place of.
    var replaces: String? = nil
  }

  public func run(_ data: Data, path: String, print: Bool) throws -> Outcome {
    let saved = try SavedPlan(data)
    guard saved.isIntact else { throw PlanInvalid(reason: "does not hash to its name") }
    let codex = CodexLink(home: home, files: DiskFileProbe(), writer: writer, clean: clean)
    let access = try codex.access(saved, principals: try principals(saved), moved: moved)
    let sections = try sections(saved, access: access)
    let screen = LinkScreen(
      home: home.path, otherHome: otherHome, clean: clean)
    let hook = hookLink()
    let bindings =
      try hook.map {
        try $0.all(saved, principals: try principals(saved), printing: print)
      } ?? []
    if print {
      let items = sections.map {
        LinkScreen.Item(path: $0.link.path, agent: $0.link.agent, isNew: false, block: $0.block)
      }
      return .printed(
        screen.printed(items) + (try hook?.printed(bindings, saved: saved) ?? [])
          + (try codex.printed(access)))
    }
    let recorded = try LinkJournal.read(planSHA256: saved.sha256, home: home).intents
    let first = try read(sections, recorded: recorded)
    let pending = first.filter { $0.state == .absent }
    try finishEarlierRun(first, planSHA256: saved.sha256)
    try hook?.finishEarlierRun(planSHA256: saved.sha256)
    let hooked = try hook?.work(bindings, planSHA256: saved.sha256) ?? HookLink.Work()
    try codex.finishEarlierRun(planSHA256: saved.sha256)
    let linking = try !access.isEmpty && codex.linkIsMissing()
    let unruled = codex.unruled(access)
    let asks = !pending.isEmpty || !hooked.isEmpty || linking
    guard asks || !unruled.isEmpty else { return .alreadyLinked }
    guard prompt.isInteractive else {
      throw ApplyRefused(code: "no_terminal", reason: "run it yourself in a terminal")
    }
    var files: [String] = []
    if asks {
      files = try confirmed(
        saved, path: path, sections: sections, first: first, pending: pending, hook: hook,
        bindings: bindings, hooked: hooked, codex: linking ? codex : nil, screen: screen)
    }
    // Asked apart from the rest, and yes unless the person says otherwise.
    if !unruled.isEmpty {
      let answer = prompt.ask(codex.question(unruled, short: screen.short))?.lowercased()
      if let answer, ["", "y", "yes"].contains(answer) {
        files += try allow(unruled, by: codex, planSHA256: saved.sha256)
      }
    }
    return files.isEmpty ? .alreadyLinked : .linked(files)
  }

  /// Writes the rules after a yes, with the record of apply held: an undo cannot go between.
  private func allow(_ access: [CodexLink.Access], by codex: CodexLink, planSHA256: String) throws
    -> [String]
  {
    let applied = try heldRecord(planSHA256)
    defer { withExtendedLifetime(applied) {} }
    do {
      // The plan uses the link, also when it was there: its undo has to know.
      try codex.makeLink(planSHA256: planSHA256)
      return try codex.writeRules(access, planSHA256: planSHA256)
    } catch let refused as ApplyRefused {
      // The link, and maybe a rule, are there by now.
      throw ApplyIncomplete(reason: "\(refused.reason); run it again to go on")
    } catch let incomplete as ApplyIncomplete {
      throw incomplete
    } catch {
      throw ApplyIncomplete(reason: "\(clean("\(error)")); run it again to go on")
    }
  }

  /// The one question about the instruction files, the hooks and the link, and what follows a
  /// yes. Returns the files written.
  private func confirmed(
    _ saved: SavedPlan, path: String, sections: [Section], first: [Reading], pending: [Reading],
    hook: HookLink?, bindings: [HookLink.Binding], hooked: HookLink.Work, codex: CodexLink?,
    screen: LinkScreen
  ) throws -> [String] {
    let items = pending.map {
      LinkScreen.Item(
        path: $0.section.link.path, agent: $0.section.link.agent, isNew: $0.data == nil,
        block: $0.section.block, isUpdate: $0.replaces != nil)
    }
    let linkLines =
      codex.map { ["  new     \(screen.short($0.link))   (a link to commline-agent, for Codex)"] }
      ?? []
    let question = screen.text(
      plan: path, sha256: saved.sha256, items: items,
      hooks: try hook?.screen(hooked, short: screen.short) ?? [], link: linkLines)
    let answer = prompt.ask(question)?.lowercased()
    guard answer == "y" || answer == "yes" else {
      throw ApplyRefused(code: "declined", reason: "not confirmed")
    }
    // The question may have stood for long: what was shown has to be true still.
    let second = try read(
      sections, recorded: try LinkJournal.read(planSHA256: saved.sha256, home: home).intents)
    guard second.map(\.data) == first.map(\.data) else {
      let moved = zip(first, second).filter { $0.data != $1.data }.map(\.0.section.link.path)
      throw ApplyRefused(
        code: "target_changed",
        reason: "changed while you read the question: \(moved.map(clean).joined(separator: ", ")); "
          + "run it again")
    }
    // Where the hooks go is looked at again too: a folder can have become a link meanwhile.
    let now = try hook.map { try $0.all(saved, principals: try principals(saved)) } ?? []
    guard now == bindings,
      try hook?.work(bindings, planSHA256: saved.sha256) ?? HookLink.Work() == hooked
    else {
      throw ApplyRefused(
        code: "target_changed",
        reason: "a client file or a binding changed while you read the question; run it again")
    }
    // The record of apply is held while the files are written: an undo cannot put it away, and
    // one that did while the question stood is seen.
    let applied = try heldRecord(saved.sha256)
    var files = pending.isEmpty ? [] : try write(pending, planSHA256: saved.sha256)
    do {
      // Before the bindings that name it.
      if let codex {
        try codex.makeLink(planSHA256: saved.sha256)
        files.append(codex.link)
      }
      files += try hook?.write(hooked, planSHA256: saved.sha256) ?? []
    } catch let refused as ApplyRefused where files.isEmpty {
      throw refused
    } catch let incomplete as ApplyIncomplete {
      throw incomplete
    } catch {
      throw ApplyIncomplete(reason: "\(clean("\(error)")); run it again to go on")
    }
    withExtendedLifetime(applied) {}
    return files
  }

  private func hookLink() -> HookLink? {
    hooks.map {
      HookLink(
        home: home, files: DiskFileProbe(), moved: moved, writer: writer, runner: $0, clean: clean,
        atHome: ShellLine.home(otherHome ? home : nil))
    }
  }

  /// The principal the run made for each agent on commline.
  private func principals(_ saved: SavedPlan) throws -> [String: String] {
    let applied: ApplyJournal.State
    do {
      applied = try ApplyJournal.read(planSHA256: saved.sha256, home: home)
    } catch {
      throw ApplyRefused(code: "record_unusable", reason: "the record of apply: \(error)")
    }
    return Dictionary(
      saved.steps.compactMap { step -> (String, String)? in
        guard step.arguments.starts(with: ["agent", "add"]), let id = applied.made[step.id]
        else { return nil }
        return (ApplyStoreSteps.value("--name", step.arguments), id)
      }, uniquingKeysWith: { first, _ in first })
  }

  // MARK: - What goes where

  private func sections(_ saved: SavedPlan, access: [CodexLink.Access]) throws -> [Section] {
    let answers = try SetupAnswers.parse(saved.answers)
    let applied: ApplyJournal.State
    do {
      applied = try ApplyJournal.read(planSHA256: saved.sha256, home: home)
    } catch {
      throw ApplyRefused(code: "record_unusable", reason: "the record of apply: \(error)")
    }
    guard applied.undone.isEmpty else {
      throw ApplyRefused(
        code: "partly_undone",
        reason: "this plan is partly undone; run `commline setup undo\(atHome)` again until "
          + "nothing is kept")
    }
    guard applied.finished else {
      throw ApplyRefused(
        code: "not_applied",
        reason: "this plan was not applied; run `commline setup apply\(atHome)` first")
    }
    let layout = HostLayout(home: home)
    let onFile = Set(MailboxSeats(answers).boxes.flatMap(\.seats).map(\.agent.name))
    let groups = Dictionary(
      answers.groups.flatMap { group in group.agents.map { ($0.name, group.name) } },
      uniquingKeysWith: { first, _ in first })
    let principals = try principals(saved)
    let codexAgents = Set(
      answers.groups.flatMap(\.agents).filter { $0.client == .codex }.map(\.name))
    return try saved.links.filter { $0.kind == .instruction }.map { link in
      let group = groups[link.agent] ?? ""
      if onFile.contains(link.agent) {
        let program = MailLayout(home: home).binFolder.appendingPathComponent("agent-mail").path
        return Section(
          link: link,
          block: MailBlock.mailbox(agent: link.agent, group: group, program: program))
      }
      guard let id = principals[link.agent] else {
        throw ApplyRefused(
          code: "not_applied", reason: "no principal was recorded for \(clean(link.agent))")
      }
      let file = layout.storeFolder.appendingPathComponent("agents/\(id).md")
      guard DiskFileProbe().kind(of: file.path) == .file else {
        throw ApplyRefused(
          code: "not_applied", reason: "\(clean(file.path)) is not there; run apply again")
      }
      let plain = MailBlock.commline(agent: link.agent, group: group, instructions: file.path)
      guard codexAgents.contains(link.agent) else { return Section(link: link, block: plain) }
      let command = CodexLink.access(home: home, agent: link.agent, principal: id).command
      let block = MailBlock.commline(
        agent: link.agent, group: group, instructions: file.path, codexCommand: command)
      // With no access to give now, the Codex section of an earlier run still holds.
      return access.contains { $0.agent == link.agent }
        ? Section(link: link, block: block, earlier: plain)
        : Section(link: link, block: plain, accepted: block)
    }
  }

  private func read(_ sections: [Section], recorded: [String: LinkJournal.Intent]) throws
    -> [Reading]
  {
    try sections.map { section in
      let path = section.link.path
      do {
        let data = try target.read(path)
        var state = data.map { MailBlock.state(of: section.block, in: $0) } ?? .absent
        if state == .differs, let accepted = section.accepted, let data {
          state = MailBlock.state(of: accepted, in: data)
        }
        if state == .differs, let earlier = section.earlier, let data,
          MailBlock.state(of: earlier, in: data) == .present
        {
          // A section this plan did not write, such as a pasted one, is left as it is.
          guard recorded[path] != nil else {
            return Reading(section: section, data: data, state: .present)
          }
          return Reading(section: section, data: data, state: .absent, replaces: earlier)
        }
        guard state != .differs else {
          throw ApplyRefused(
            code: "block_differs",
            reason: "\(clean(path)) holds a mail marker and not the section this writes")
        }
        return Reading(section: section, data: data, state: state)
      } catch let refusal as LinkTarget.Refusal {
        throw ApplyRefused(
          code: refusal.code.rawValue,
          reason: "\(clean(path)): \(refusal.reason); \(refusal.wayOut)")
      }
    }
  }

  // MARK: - The run

  /// An earlier run may have been cut off after the exchange: the old bytes of the file then lie
  /// beside it. They are removed whatever the file holds now, and a block that is there as that
  /// run meant it to be is written down as done.
  private func finishEarlierRun(_ readings: [Reading], planSHA256: String) throws {
    guard FileManager.default.fileExists(atPath: LinkJournal.url(planSHA256, home: home).path)
    else { return }
    let journal = try openJournal(planSHA256)
    for reading in readings {
      let path = reading.section.link.path
      guard journal.state.intents[path] != nil, !journal.state.done.contains(path) else {
        continue
      }
      try Temporaries.require(
        try Temporaries.remove(of: path, state: journal.state, clean: clean))
      if reading.state == .present { try journal.done(path) }
    }
  }

  private func heldRecord(_ planSHA256: String) throws -> ApplyJournal {
    let gone = ApplyRefused(
      code: "not_applied", reason: "the plan was undone while you read the question")
    guard
      FileManager.default.fileExists(atPath: ApplyJournal.url(planSHA256, home: home).path)
    else { throw gone }
    do {
      let journal = try ApplyJournal.open(planSHA256: planSHA256, home: home)
      guard journal.state.finished, journal.state.undone.isEmpty else { throw gone }
      return journal
    } catch ApplyJournal.Failure.busy {
      throw ApplyRefused(code: "record_unusable", reason: "another run holds this plan")
    }
  }

  private func openJournal(_ planSHA256: String) throws -> LinkJournal {
    do {
      return try LinkJournal.open(planSHA256: planSHA256, home: home)
    } catch ApplyJournal.Failure.busy {
      throw ApplyRefused(code: "record_unusable", reason: "another run holds this plan")
    } catch {
      throw ApplyRefused(code: "record_unusable", reason: "\(error)")
    }
  }

  private func write(_ pending: [Reading], planSHA256: String) throws -> [String] {
    let journal = try openJournal(planSHA256)
    // A run that was cut off knows which file it meant to write; any other state is not its own.
    for reading in pending {
      let path = reading.section.link.path
      // A section to be replaced was read and found whole: nothing is guessed about it.
      guard reading.replaces == nil, let earlier = journal.state.intents[path],
        !journal.state.done.contains(path)
      else {
        continue
      }
      let now = reading.data.map(Self.hash) ?? "absent"
      guard now == earlier.before || now == earlier.after else {
        throw ApplyRefused(
          code: "record_differs",
          reason: "\(clean(path)) is neither as it was before the run that stopped nor as that run "
            + "left it; to start over move the record aside: \(clean(journal.url.path))")
      }
    }
    var written: [String] = []
    for reading in pending {
      do {
        try add(reading, journal: journal)
        written.append(reading.section.link.path)
      } catch let incomplete as ApplyIncomplete {
        throw incomplete
      } catch let refused as ApplyRefused where written.isEmpty {
        throw refused
      } catch let refused as ApplyRefused {
        throw ApplyIncomplete(reason: "\(refused.reason); run it again to go on")
      } catch let refusal as LinkTarget.Refusal {
        throw ApplyIncomplete(
          reason: "\(clean(refusal.path)): \(refusal.reason); run it again to go on")
      } catch {
        throw ApplyIncomplete(
          reason: "\(clean("\(error)")); the record of the run is "
            + "\(clean(journal.url.path)); run it again to go on")
      }
    }
    return written
  }

  private func add(_ reading: Reading, journal: LinkJournal) throws {
    let link = reading.section.link
    let change = try change(for: reading, recorded: journal.state.intents[link.path])
    let temporary = ".commline-link-\(UUID().uuidString.prefix(8)).tmp"
    try Temporaries.require(
      try Temporaries.remove(of: link.path, state: journal.state, clean: clean))
    let new = change.new
    try journal.intend(
      .init(
        path: link.path, agent: link.agent, added: change.added, before: change.before,
        after: Self.hash(new), temporary: temporary))
    do {
      try writer.write(new, to: link.path, over: reading.data, temporary: temporary)
    } catch PersonFileWriter.Failure.changed {
      throw ApplyRefused(
        code: "target_changed",
        reason: "\(clean(link.path)) changed before it was written; run it again")
    }
    // What is there now is read again: the write is believed only when it can be seen.
    guard try target.read(link.path) == new else {
      throw ApplyIncomplete(reason: "\(clean(link.path)) is not as it was written")
    }
    try journal.done(link.path)
  }

  /// The file as it is to be, what of it is ours, and what undo is to find without that.
  private func change(for reading: Reading, recorded: LinkJournal.Intent?) throws
    -> (new: Data, added: Data, before: String)
  {
    let block = reading.section.block
    let mixed = ApplyRefused(
      code: "target_line_endings", reason: "\(clean(reading.section.link.path)) mixes line ends")
    if let earlier = reading.replaces, let data = reading.data, let recorded {
      guard let new = MailBlock.replacing(earlier, with: block, in: data),
        let added = MailBlock.replacing(earlier, with: block, in: recorded.added)
          ?? MailBlock.addition(of: block, to: nil)
      else { throw mixed }
      // A file the person wrote into since is not put back to what it was before the first run.
      let untouched = Self.hash(data) == recorded.after
      return (new, added, untouched ? recorded.before : Self.hash(data))
    }
    guard let added = MailBlock.addition(of: block, to: reading.data) else { throw mixed }
    return ((reading.data ?? Data()) + added, added, reading.data.map(Self.hash) ?? "absent")
  }

  private static func hash(_ data: Data) -> String { PlanSteps.hex(data) }
}
