import CommunicationLineInstall
import Foundation

/// The person at the keyboard. An agent that runs apply from a script has no terminal.
public protocol ConsentPrompt {
  var isInteractive: Bool { get }
  func ask(_ question: String) -> String?
}

/// The programs that do the steps.
public protocol ApplyRunner {
  /// Whether the installed mail programs are those of this release.
  func mailToolIsThisRelease() -> Bool
  func installMail() throws
  /// Runs `mail-settings apply` on the terminal of the person and returns its exit status.
  func mailSettings(planFile: String, sha256: String, settingsFolder: String) throws -> Int32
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

  /// The status of the kit that says nothing was changed.
  private static let kitRefused: Int32 = 3

  private let home: URL
  private let otherHome: Bool
  private let prompt: any ConsentPrompt
  private let runner: any ApplyRunner
  private let clean: (String) -> String
  private let discover: ([String]) -> DiscoveryReport
  private let existing: (DiscoveryReport) throws -> ExistingAccess
  private let files: any FileProbe = DiskFileProbe()

  /// `discover` looks at the machine with the mailboxes of the answers; `existing` asks a running
  /// service which rights it holds.
  public init(
    home: URL, otherHome: Bool = false, prompt: any ConsentPrompt, runner: any ApplyRunner,
    clean: @escaping (String) -> String,
    discover: @escaping ([String]) -> DiscoveryReport,
    existing: @escaping (DiscoveryReport) throws -> ExistingAccess
  ) {
    self.home = home.standardizedFileURL
    self.otherHome = otherHome
    self.prompt = prompt
    self.runner = runner
    self.clean = clean
    self.discover = discover
    self.existing = existing
  }

  public func run(_ data: Data, path: String) throws -> Outcome {
    let saved = try SavedPlan(data)
    // Only a file that hashes to its name may claim the journal of that name.
    let earlier =
      saved.isIntact
      ? try ApplyJournal.read(planSHA256: saved.sha256, home: home) : ApplyJournal.State()
    if earlier.finished {
      try requireStillThere(saved)
      return .alreadyApplied
    }
    let plan = try rebuild(saved, after: earlier)
    try requireRunnable(plan)
    guard prompt.isInteractive else {
      throw ApplyRefused(code: "no_terminal", reason: "run it yourself in a terminal")
    }
    let screen = ApplyScreen(
      home: home, otherHome: otherHome, exists: { files.kind(of: $0) != .absent }, clean: clean)
    let done = finished(saved, earlier)
    let answer = prompt.ask(screen.text(plan, path: path, done: done))?.lowercased()
    guard answer == "y" || answer == "yes" else {
      throw ApplyRefused(code: "declined", reason: "not confirmed")
    }
    let journal = try ApplyJournal.open(planSHA256: saved.sha256, home: home)
    // Another run may have gone in while the question stood.
    guard journal.state == earlier else {
      throw ApplyRefused(code: "plan_changed", reason: "another run of this plan came in between")
    }
    try execute(saved, data: data, journal: journal)
    return .applied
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
    let held = try existing(report)
    var probe = files
    let resumes = !journal.started.isEmpty
    if resumes {
      let resumed = ResumedRun(saved: saved, journal: journal)
      let changed = resumed.changedFiles(files)
      guard changed.isEmpty else {
        throw ApplyRefused(
          code: "plan_changed",
          reason: "changed since the run that stopped: \(changed.joined(separator: ", "))")
      }
      report = resumed.asBefore(report)
      probe = resumed.files(files)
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

  private func requireStillThere(_ saved: SavedPlan) throws {
    let gone = saved.steps.flatMap(\.writes).map(\.path).filter { files.kind(of: $0) == .absent }
    guard gone.isEmpty else {
      throw ApplyRefused(
        code: "plan_changed",
        reason: "it was applied, and these are gone since: \(Set(gone).sorted()); make a new plan")
    }
  }

  /// This version runs the mail programs only.
  private func requireRunnable(_ plan: SetupPlan) throws {
    let runs = plan.steps.allSatisfy { step in
      step.program == "mail-settings"
        ? !step.arguments.contains("--principal")
        : step.arguments.starts(with: ["install", "--mail-only"])
    }
    guard runs else {
      throw ApplyRefused(
        code: "not_supported_yet",
        reason: "this version applies plans for the file channel only")
    }
    let installs = plan.steps.contains { $0.program == "commline" }
    let tool = MailLayout(home: home).binFolder.appendingPathComponent("mail-settings").path
    let needed = plan.steps.contains { $0.program == "mail-settings" }
    guard !needed || installs || files.kind(of: tool) != .absent else {
      throw ApplyRefused(code: "not_installed", reason: "\(tool) is not there")
    }
  }

  // MARK: - The run

  private func execute(_ saved: SavedPlan, data: Data, journal: ApplyJournal) throws {
    let done = finished(saved, journal.state)
    let left = saved.steps.filter { !done.contains($0.id) }
    for step in left where step.program == "commline" {
      try record(journal, [step]) { try runner.installMail() }
    }
    let mail = left.filter { $0.program == "mail-settings" }
    if let first = mail.first,
      let option = first.arguments.firstIndex(of: "--settings-dir"),
      option + 1 < first.arguments.count
    {
      // The tool reads a private copy of the bytes that were approved.
      let copy = journal.url.deletingPathExtension().appendingPathExtension("plan.json")
      try? FileManager.default.removeItem(at: copy)
      guard
        FileManager.default.createFile(
          atPath: copy.path, contents: data, attributes: [.posixPermissions: 0o600])
      else { throw ApplyIncomplete(reason: "\(copy.path) cannot be written") }
      for step in mail { try journal.start(step.id, writes: step.writes) }
      let status = try runner.mailSettings(
        planFile: copy.path, sha256: PlanSteps.hex(data),
        settingsFolder: first.arguments[option + 1])
      guard status == 0 else {
        let code = status == Self.kitRefused ? "refused" : "failed"
        for step in mail { try journal.failed(step.id, code: code) }
        throw ApplyIncomplete(
          reason: "mail-settings ended with status \(status); run the command again to go on")
      }
      for step in mail { try journal.done(step.id, writes: try after(step)) }
    }
    try journal.finish()
  }

  private func record(
    _ journal: ApplyJournal, _ steps: [SavedPlan.Step], _ work: () throws -> Void
  ) throws {
    for step in steps { try journal.start(step.id, writes: step.writes) }
    do {
      try work()
    } catch {
      for step in steps { try journal.failed(step.id, code: "failed") }
      throw ApplyIncomplete(reason: "\(error); run the command again to go on")
    }
    for step in steps { try journal.done(step.id, writes: try after(step)) }
  }

  private func after(_ step: SavedPlan.Step) throws -> [SetupPlan.Write] {
    try step.writes.map {
      SetupPlan.Write(path: $0.path, before: try ResumedRun.hash(of: $0.path, files: files))
    }
  }
}
