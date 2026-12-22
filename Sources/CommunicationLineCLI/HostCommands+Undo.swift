import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation

extension Programs {
  /// The same mail tool, and the uninstall that keeps the store.
  struct Undoing: UndoRunner {
    let programs: Programs
    let remove: () throws -> Void

    func mailSettings(
      planFile: String, sha256: String, settingsFolder: String, bindings: [String]
    ) throws -> Int32 {
      try programs.mailSettings(
        planFile: planFile, sha256: sha256, settingsFolder: settingsFolder, bindings: bindings)
    }

    func uninstall() throws { try remove() }
  }
}

extension SystemHostCommands {
  public func undo(
    home: String?, planFile: String?, journalFile: String?, dryRun: Bool,
    ownerToken: (String) throws -> String, asJSON: Bool
  ) throws -> UndoOutput {
    let layout = layout(for: home)
    guard let path = try planFile ?? UndoRecords.planCopy(journalFile, home: layout.home) else {
      return try Self.undone(.nothing, asJSON: asJSON)
    }
    let data: Data
    do {
      data = try DiskFileProbe().contents(of: path, limit: Self.planLimit)
    } catch {
      throw PlanInvalid(reason: "cannot be read: \(error)")
    }
    let programs = Programs(
      installer: {}, serviceInstaller: {},
      tool: MailLayout(home: layout.home).binFolder.appendingPathComponent("mail-settings").path,
      run: runTool)
    let runner = Programs.Undoing(programs: programs) {
      _ = try self.uninstall(home: home, deleteData: false, asJSON: false)
    }
    let tokenPath = layout.ownerTokenURL.path
    // The token is read when it is needed and is kept nowhere.
    let outcome = try withoutActuallyEscaping(ownerToken) { ownerToken in
      try SetupUndo(
        home: layout.home,
        otherHome: layout.home.standardizedFileURL.path
          != self.layout(for: nil).home.standardizedFileURL.path,
        prompt: Person(isInteractive: interactive, answer: askPerson), runner: runner,
        connect: connect, ownerToken: { try ownerToken(tokenPath) },
        clean: { Renderer.escaped($0) }
      ).run(data, dryRun: dryRun)
    }
    return try Self.undone(outcome, asJSON: asJSON)
  }

  private static func undone(_ outcome: SetupUndo.Outcome, asJSON: Bool) throws -> UndoOutput {
    var result = "nothing"
    var kept: [String] = []
    var planned: [String] = []
    switch outcome {
    case .nothing: break
    case .planned(let lines):
      result = "planned"
      planned = lines
    case .undone(let left):
      result = "undone"
      kept = left
    }
    if asJSON {
      var fields: [String: WireValue] = [
        "version": .integer(1), "result": .string(result),
        "kept": .array(kept.map { .string($0) }),
      ]
      if result == "planned" { fields["lines"] = .array(planned.map { .string($0) }) }
      return UndoOutput(lines: [try line(.object(fields))], kept: !kept.isEmpty)
    }
    let lines: [String] =
      switch outcome {
      case .nothing: ["nothing to undo"]
      case .planned(let screen): screen
      case .undone(let left):
        ["undone"] + (left.isEmpty ? [] : ["kept:"] + left.map { "  " + $0 })
      }
    return UndoOutput(lines: lines, kept: !kept.isEmpty)
  }
}
