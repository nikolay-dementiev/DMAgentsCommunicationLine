import CommunicationLineInstall
import CommunicationLineWire
import Foundation

/// The person at the keyboard. An agent that runs apply from a script has no terminal.
public protocol ConsentPrompt {
  var isInteractive: Bool { get }
  func ask(_ question: String) -> String?
}

/// The programs that do the steps.
public protocol ApplyRunner {
  func installMail() throws
  /// `commline install`: the programs, the store and the service.
  func installService() throws
  /// Runs `mail-settings apply` on the terminal of the person and returns its exit status.
  func mailSettings(
    planFile: String, sha256: String, settingsFolder: String, bindings: [String]
  ) throws -> Int32
}

/// Nothing was changed.
public struct ApplyRefused: Error, Equatable {
  public let code: String
  public let reason: String
  public init(code: String, reason: String) {
    self.code = code
    self.reason = reason
  }
}

/// Something was done, and the journal says what.
public struct ApplyIncomplete: Error, Equatable {
  public let reason: String
  public init(reason: String) { self.reason = reason }
}

/// Runs an approved plan. Nothing is taken from the plan file but its answers: the plan is made
/// again on this machine, shown, and run only when the file says the same.
public struct SetupApply {
  public enum Outcome: Equatable, Sendable {
    case applied, alreadyApplied
  }

  /// The statuses of the kit that say nothing was changed: it does not know the command, or refused.
  private static let kitUnknownCommand: Int32 = 2
  private static let kitRefused: Int32 = 3

  private let home: URL
  private let otherHome: Bool
  private let prompt: any ConsentPrompt
  private let runner: any ApplyRunner
  private let connect: (String) -> any ServiceConnection
  private let ownerToken: () throws -> String
  private let clean: (String) -> String
  private let discover: ([String]) -> DiscoveryReport
  private let existing: (DiscoveryReport) throws -> ExistingAccess
  private let files: any FileProbe = DiskFileProbe()

  /// `ownerToken` is asked only when a step or a check needs the service. `discover` looks at the machine with the mailboxes of the answers; `existing` asks a running
  /// service which rights it holds.
  public init(
    home: URL, otherHome: Bool = false, prompt: any ConsentPrompt, runner: any ApplyRunner,
    connect: @escaping (String) -> any ServiceConnection,
    ownerToken: @escaping () throws -> String,
    clean: @escaping (String) -> String,
    discover: @escaping ([String]) -> DiscoveryReport,
    existing: @escaping (DiscoveryReport) throws -> ExistingAccess
  ) {
    self.home = home.standardizedFileURL
    self.otherHome = otherHome
    self.prompt = prompt
    self.runner = runner
    self.connect = connect
    self.ownerToken = ownerToken
    self.clean = clean
    self.discover = discover
    self.existing = existing
  }

  public func run(_ data: Data, path: String) throws -> Outcome {
    let saved = try SavedPlan(data)
    // Only a file that hashes to its name may claim the journal of that name.
    let recorded =
      saved.isIntact
      ? try usingRecord(saved) { try ApplyJournal.read(planSHA256: saved.sha256, home: home) }
      : ApplyJournal.State()
    if recorded.finished, isStillThere(saved) { return .alreadyApplied }
    // A finished plan whose files are gone is run from the start, checked and asked like any other.
    let earlier = recorded.finished ? ApplyJournal.State() : recorded
    let plan = try rebuild(saved, after: earlier)
    try requireRunnable(plan, done: earlier.done)
    guard prompt.isInteractive else {
      throw ApplyRefused(code: "no_terminal", reason: "run it yourself in a terminal")
    }
    let screen = ApplyScreen(
      home: home, otherHome: otherHome, exists: { files.kind(of: $0) != .absent }, clean: clean)
    let done = finished(saved, earlier)
    let leftovers = try leftovers(saved, earlier)
    let question = screen.text(
      plan, path: path, done: done, continues: !earlier.started.isEmpty,
      leftovers: leftovers.map { ($0.agent, $0.principal) })
    let answer = prompt.ask(question)?.lowercased()
    guard answer == "y" || answer == "yes" else {
      throw ApplyRefused(code: "declined", reason: "not confirmed")
    }
    // The question may have stood for long: what was shown has to be true still.
    _ = try rebuild(saved, after: earlier)
    let journal = try usingRecord(saved) {
      try ApplyJournal.open(planSHA256: saved.sha256, home: home)
    }
    // Another run may have gone in while the question stood.
    guard journal.state == recorded else {
      throw ApplyRefused(code: "plan_changed", reason: "another run of this plan came in between")
    }
    do {
      if recorded.finished { try journal.restart() }
      try execute(
        saved, data: data, journal: journal, shown: Set(leftovers.map(\.principal)))
    } catch let stopped as ApplyIncomplete {
      throw stopped
    } catch let refused as ApplyRefused {
      throw refused
    } catch {
      throw ApplyIncomplete(reason: "\(error); the record of the run is \(journal.url.path)")
    }
    return .applied
  }

  private func usingRecord<Value>(_ saved: SavedPlan, _ work: () throws -> Value) throws -> Value {
    do {
      return try work()
    } catch ApplyJournal.Failure.busy {
      throw ApplyRefused(code: "record_unusable", reason: "another run holds this plan")
    } catch {
      let path = ApplyJournal.url(saved.sha256, home: home).path
      throw ApplyRefused(
        code: "record_unusable", reason: "\(path): \(error); move it aside to start over")
    }
  }

  // MARK: - Before the question

  /// The mail tool is given the whole plan, so its steps are done only when all of them are. A
  /// record that marks some of them hides none from the screen.
  private func finished(_ saved: SavedPlan, _ journal: ApplyJournal.State) -> Set<String> {
    let mail = Set(saved.steps.filter { $0.program == "mail-settings" }.map(\.id))
    return mail.isSubset(of: journal.done) ? journal.done : journal.done.subtracting(mail)
  }

  private func rebuild(_ saved: SavedPlan, after journal: ApplyJournal.State) throws -> SetupPlan {
    let answers = try SetupAnswers.parse(saved.answers)
    var report = discover(answers.mailboxes.map(\.path))
    let installs = saved.steps.filter { $0.arguments.first == "install" }
    let unfinished = installs.contains { !journal.done.contains($0.id) }
    // No agent is begun before commline is installed, so no run can have written this.
    guard
      !unfinished
        || !saved.steps.contains(where: {
          $0.arguments.starts(with: ["agent", "add"]) && journal.started.contains($0.id)
        })
    else {
      throw ApplyRefused(
        code: "record_unusable",
        reason: "\(ApplyJournal.url(saved.sha256, home: home).path) says an agent was begun before "
          + "commline was installed; move it aside to start over")
    }
    // While the run's own install is half done there is no service to ask: the step repairs it.
    let halfInstalled =
      saved.commline != "running" && unfinished
      && installs.contains { journal.started.contains($0.id) }
    var held = halfInstalled ? ExistingAccess() : try existing(report)
    var probe = files
    let resumes = !journal.started.isEmpty
    if resumes {
      let resumed = ResumedRun(saved: saved, journal: journal)
      let changed = resumed.changedFiles(files)
      guard changed.isEmpty else {
        throw ApplyRefused(
          code: "plan_changed",
          reason: "changed since the run that stopped: \(changed.joined(separator: ", ")); "
            + "to start over, move the record \(ApplyJournal.url(saved.sha256, home: home).path) aside"
        )
      }
      report = resumed.asBefore(report)
      held = resumed.asBefore(held)
      probe = resumed.files(files, home: home)
    }
    let plan: SetupPlan
    do {
      plan = try SetupPlanner(home: home, discovery: report, files: probe)
        .plan(answers, data: saved.answers, existing: held, planPath: "")
    } catch let refused as PlanRefused {
      throw ApplyRefused(
        code: "plan_changed",
        reason: refused.failures.map { "\($0.field): \($0.reason)" }.joined(separator: "; "))
    }
    let differences = saved.differences(from: plan, fileHashes: !resumes)
    guard differences.isEmpty else {
      throw ApplyRefused(
        code: "plan_changed",
        reason: "this machine or the plan file is not as planned: "
          + differences.joined(separator: ", ") + "; make a new plan")
    }
    return plan
  }

  private func isStillThere(_ saved: SavedPlan) -> Bool {
    saved.steps.flatMap(\.writes).allSatisfy { files.kind(of: $0.path) != .absent }
  }

  private func requireRunnable(_ plan: SetupPlan, done: Set<String>) throws {
    let left = plan.steps.enumerated().filter { !done.contains("step-\($0.offset + 1)") }
      .map(\.element)
    let installs = left.contains { $0.arguments.first == "install" }
    let tool = MailLayout(home: home).binFolder.appendingPathComponent("mail-settings").path
    let needed = plan.steps.contains { $0.program == "mail-settings" }
    guard !needed || installs || files.kind(of: tool) != .absent else {
      throw ApplyRefused(code: "not_installed", reason: "\(tool) is not there")
    }
    // After an install the token is there; without one it has to be there now.
    let asks = left.contains { $0.program == "commline" && $0.arguments.first != "install" }
    guard asks, !installs else { return }
    do {
      _ = try ownerToken()
    } catch {
      throw ApplyRefused(code: "no_owner_token", reason: "\(error)")
    }
  }

  /// What the cut `agent add` steps left in the store, which the run will disable.
  private func leftovers(_ saved: SavedPlan, _ journal: ApplyJournal.State) throws
    -> [(agent: String, principal: String)]
  {
    let cut = saved.steps.filter {
      $0.arguments.starts(with: ["agent", "add"]) && journal.started.contains($0.id)
        && !journal.done.contains($0.id)
    }
    guard !cut.isEmpty, discover([]).commline.state == .running else { return [] }
    do {
      let store = try store()
      return try cut.flatMap { step in
        try store.leftovers(step.arguments).map {
          (ApplyStoreSteps.value("--name", step.arguments), $0)
        }
      }
    } catch let refused as ApplyRefused {
      throw refused
    } catch {
      throw ApplyRefused(code: "store_unreadable", reason: "\(error)")
    }
  }

  private func store() throws -> ApplyStoreSteps {
    ApplyStoreSteps(layout: HostLayout(home: home), connect: connect, token: try ownerToken())
  }

  // MARK: - The run

  private func execute(
    _ saved: SavedPlan, data: Data, journal: ApplyJournal, shown: Set<String>
  ) throws {
    // The approved bytes are kept beside the record: `setup undo` reads them, and the mail tool
    // runs from them.
    let copy = journal.url.deletingPathExtension().appendingPathExtension("plan.json")
    try keep(data, at: copy)
    let done = finished(saved, journal.state)
    let left = saved.steps.filter { !done.contains($0.id) }
    for step in left where step.program == "commline" {
      try run(step, of: saved, journal: journal, shown: shown)
    }
    let mail = left.filter { $0.program == "mail-settings" }
    if let first = mail.first,
      let option = first.arguments.firstIndex(of: "--settings-dir"),
      option + 1 < first.arguments.count
    {
      let bound = mail.contains { $0.arguments.contains("--principal") }
      let principals = bound ? try recorded(saved, journal.state) : [:]
      let bindings = try mail.filter { $0.arguments.contains("--principal") }.map { step in
        let name = step.arguments.dropFirst().first ?? ""
        guard let id = principals[name] else {
          throw ApplyIncomplete(reason: "no principal was recorded for \(name)")
        }
        return name + "=" + id
      }
      for step in mail { try journal.start(step.id, writes: step.writes) }
      let status = try runner.mailSettings(
        planFile: copy.path, sha256: PlanSteps.hex(data),
        settingsFolder: first.arguments[option + 1], bindings: bindings)
      guard status == 0 else {
        let unchanged = status == Self.kitRefused || status == Self.kitUnknownCommand
        let code = unchanged ? "refused" : "failed"
        for step in mail { try journal.failed(step.id, code: code) }
        // Refused, and no run of this plan has done or begun anything else.
        if status == Self.kitRefused, journal.state.done.isEmpty, journal.state.started.isEmpty {
          throw ApplyRefused(
            code: "mail_refused", reason: "mail-settings refused; its message is above")
        }
        if status == Self.kitUnknownCommand {
          let older =
            "the installed mail programs are older and cannot apply a plan; run "
            + "commline install --mail-only, then run this again"
          if journal.state.done.isEmpty {
            throw ApplyRefused(code: "not_installed", reason: older)
          }
          throw ApplyIncomplete(reason: older)
        }
        throw ApplyIncomplete(
          reason: "mail-settings ended with status \(status); run the command again to go on")
      }
      for step in mail { try journal.done(step.id, writes: try after(step)) }
    }
    try journal.finish()
  }

  private func keep(_ data: Data, at copy: URL) throws {
    do {
      try FileManager.default.removeItem(at: copy)
    } catch CocoaError.fileNoSuchFile {
      // No earlier run left one.
    }
    guard
      FileManager.default.createFile(
        atPath: copy.path, contents: data, attributes: [.posixPermissions: 0o600])
    else { throw ApplyIncomplete(reason: "\(copy.path) cannot be written") }
  }

  /// One step of `commline`, written down before it runs.
  private func run(
    _ step: SavedPlan.Step, of saved: SavedPlan, journal: ApplyJournal, shown: Set<String>
  ) throws {
    let words = step.arguments
    if words.starts(with: ["agent", "add"]) { try refuseUnseenRights(saved, journal.state) }
    let again = journal.state.started.contains(step.id)
    try journal.start(step.id, writes: step.writes)
    var made: String?
    var added: Bool?
    do {
      if words.first == "install" {
        try words.contains("--mail-only") ? runner.installMail() : runner.installService()
      } else {
        let store = try store()
        if words.starts(with: ["agent", "add"]) {
          made = try store.addAgent(words, again: again, shown: shown)
        } else if words.starts(with: ["grant", "add"]) {
          let new = try store.grant(words, principals: try recorded(saved, journal.state))
          // Its reader is an agent of this run, so a grant an earlier try left is this run's too.
          added = new || again
        } else {
          let new = try store.allow(words)
          // A rule between groups may be anyone's: one found by a second try cannot be told.
          added = new ? true : again ? nil : false
        }
      }
    } catch {
      do {
        try journal.failed(step.id, code: "failed")
      } catch let unrecorded {
        throw ApplyIncomplete(reason: "\(error); and it could not be recorded: \(unrecorded)")
      }
      let why = (error as? ApplyIncomplete)?.reason ?? "\(error)"
      throw ApplyIncomplete(reason: "\(why); run the command again to go on")
    }
    try journal.done(step.id, writes: try after(step), made: made, added: added)
  }

  /// A plan made while the service was off shows no right of an older store. Such a right would
  /// reach the new agents unseen, so the run stops before it makes the first one.
  private func refuseUnseenRights(_ saved: SavedPlan, _ journal: ApplyJournal.State) throws {
    let adds = saved.steps.filter { $0.arguments.starts(with: ["agent", "add"]) }
    guard saved.commline != "running", !adds.contains(where: { journal.started.contains($0.id) })
    else { return }
    let answers = try SetupAnswers.parse(saved.answers)
    let report = discover(answers.mailboxes.map(\.path))
    let access = PlanAccess(discovery: report)
      .access(answers, seats: MailboxSeats(answers), existing: try existing(report))
    guard !access.contains(where: { $0.source == "existing" }) else {
      throw ApplyIncomplete(
        reason: "the store already holds rights on these groups that the plan did not show; "
          + "make a new plan")
    }
  }

  private func recorded(_ saved: SavedPlan, _ journal: ApplyJournal.State) throws
    -> [String: String]
  {
    let made = saved.steps.compactMap { step in
      journal.made[step.id].map { (words: step.arguments, id: $0) }
    }
    return try store().recorded(made)
  }

  private func after(_ step: SavedPlan.Step) throws -> [SetupPlan.Write] {
    try step.writes.map {
      SetupPlan.Write(path: $0.path, before: try ResumedRun.hash(of: $0.path, files: files))
    }
  }
}
