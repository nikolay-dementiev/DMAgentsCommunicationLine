import CommunicationLineInstall
import CommunicationLineWire
import Foundation

/// The programs undo needs.
public protocol UndoRunner {
  /// Runs `mail-settings apply` on the terminal of the person and returns its exit status.
  func mailSettings(
    planFile: String, sha256: String, settingsFolder: String, bindings: [String]
  ) throws -> Int32
}

/// Takes back what the run of one plan made, and nothing else: what the records of apply and link
/// name, and only while it is still as they say.
public struct SetupUndo {
  public enum Outcome: Equatable, Sendable {
    case nothing
    /// `--dry-run`: the screen, and nothing was asked or changed.
    case planned([String])
    /// Everything done; `kept` is what was to be taken back and was not.
    case undone(kept: [String])
  }

  let home: URL
  let otherHome: Bool
  let prompt: any ConsentPrompt
  let runner: any UndoRunner
  let writer: any PersonFiles
  let connect: (String) -> any ServiceConnection
  let ownerToken: () throws -> String
  let clean: (String) -> String
  let files: any FileProbe = DiskFileProbe()

  public init(
    home: URL, otherHome: Bool = false, prompt: any ConsentPrompt, runner: any UndoRunner,
    writer: any PersonFiles = PersonFileWriter(),
    connect: @escaping (String) -> any ServiceConnection,
    ownerToken: @escaping () throws -> String, clean: @escaping (String) -> String
  ) {
    self.home = home.standardizedFileURL
    self.otherHome = otherHome
    self.prompt = prompt
    self.runner = runner
    self.writer = writer
    self.connect = connect
    self.ownerToken = ownerToken
    self.clean = clean
  }

  public func run(_ data: Data, dryRun: Bool) throws -> Outcome {
    let saved = try SavedPlan(data)
    guard saved.isIntact else { throw PlanInvalid(reason: "does not hash to its name") }
    let journal = ApplyJournal.url(saved.sha256, home: home)
    guard FileManager.default.fileExists(atPath: journal.path) else { return .nothing }
    let work = try read(saved, journal: nil)
    let screen = UndoScreen(home: home.path, otherHome: otherHome, clean: clean)
    let items = work.items
    if items.isEmpty {
      // Nothing to ask about. The record is put away only when nothing is left to come back for.
      if !dryRun { try settle(saved, work) }
      return work.kept.isEmpty ? .nothing : .undone(kept: work.kept)
    }
    let question = screen.text(
      sha256: saved.sha256, will: work.lines(screen), kept: work.kept + work.stays)
    if dryRun {
      return .planned(
        question.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
          .map(String.init))
    }
    guard prompt.isInteractive else {
      throw ApplyRefused(code: "no_terminal", reason: "run it yourself in a terminal")
    }
    let answer = prompt.ask(question)?.lowercased()
    guard answer == "y" || answer == "yes" else {
      throw ApplyRefused(code: "declined", reason: "not confirmed")
    }
    // Held until the records are dealt with: no apply of this plan goes in meanwhile.
    let lock: ApplyJournal
    do {
      lock = try ApplyJournal.open(planSHA256: saved.sha256, home: home)
    } catch {
      throw ApplyRefused(code: "undo_refused", reason: "another run holds this plan: \(error)")
    }
    // What was shown has to be what is there still.
    let again = try read(saved, journal: lock.state)
    guard again.items == items else {
      throw ApplyRefused(code: "undo_refused", reason: "changed while you read the question")
    }
    let kept: [String]
    do {
      kept = try UndoExecution(self, saved: saved, work: again, record: lock).run()
      // While something is kept, the record stays, so that a later run can finish.
      if kept.isEmpty { try retire(saved) }
    } catch let stopped as ApplyIncomplete {
      throw stopped
    } catch {
      throw ApplyIncomplete(reason: "\(clean("\(error)")); run it again to go on")
    }
    withExtendedLifetime(lock) {}
    return .undone(kept: kept)
  }

  private func read(_ saved: SavedPlan, journal: ApplyJournal.State?) throws -> UndoWork {
    do {
      return try UndoWork(self, saved: saved, journal: journal)
    } catch let refused as ApplyRefused {
      throw refused
    } catch {
      throw ApplyRefused(code: "undo_refused", reason: "\(error)")
    }
  }

  /// Nothing is left to take back: the record is put away, or, while something is kept, it gets
  /// what is gone already, so that nobody's later one is taken for it.
  private func settle(_ saved: SavedPlan, _ work: UndoWork) throws {
    guard !work.kept.isEmpty else { return try retire(saved) }
    guard !work.gone.isEmpty else { return }
    let record = try ApplyJournal.open(planSHA256: saved.sha256, home: home)
    for key in work.gone { try record.undone(key) }
  }

  /// The records of a plan that is taken back are kept under another name, so that the plan can
  /// be applied again.
  private func retire(_ saved: SavedPlan) throws {
    let base = ApplyJournal.url(saved.sha256, home: home).deletingLastPathComponent()
    var number = 1
    while FileManager.default.fileExists(
      atPath: base.appendingPathComponent("\(saved.sha256).undone-\(number).jsonl").path)
    {
      number += 1
    }
    try FileManager.default.moveItem(
      at: ApplyJournal.url(saved.sha256, home: home),
      to: base.appendingPathComponent("\(saved.sha256).undone-\(number).jsonl"))
    let link = LinkJournal.url(saved.sha256, home: home)
    if FileManager.default.fileExists(atPath: link.path) {
      try FileManager.default.moveItem(
        at: link, to: base.appendingPathComponent("\(saved.sha256).link-undone-\(number).jsonl"))
    }
  }
}
