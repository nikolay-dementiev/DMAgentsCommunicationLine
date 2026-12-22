import AgentMailShared
import Foundation

/// The remove steps of an undo plan, on one question. An agent goes only while the master still
/// holds it as the run added it; `remove-agent` refuses one that has mail waiting or is listed as
/// a contact, and those are kept and named.
enum ApplyRemoval {
  private struct Kept {
    let name: String
    let code: String
  }

  static func run(
    _ path: String, plan: ApplyPlan, master: MasterFile?, options: KitArguments,
    dependencies: KitDependencies
  ) async throws -> KitResult {
    var unchanged: [String] = []
    var kept: [Kept] = []
    var removable: [ApplyPlan.Add] = []
    for removal in plan.removals {
      if master?.agents[removal.name] == nil {
        unchanged.append(removal.name)
      } else if !ApplyTool.isThere(removal, in: master) {
        kept.append(Kept(name: removal.name, code: "changed"))
      } else if let refusal = try await remove(
        removal.name, extra: ["--dry-run"], options: options, dependencies: dependencies)
      {
        kept.append(Kept(name: removal.name, code: refusal.code))
      } else {
        removable.append(removal)
      }
    }
    guard !removable.isEmpty else {
      return report(options, removed: [], kept: kept, unchanged: unchanged)
    }
    guard dependencies.terminal.isInteractive else {
      throw KitFailure(code: "no_terminal", message: "this tool needs a terminal: run it yourself")
    }
    let shown = try ApplyTool.masterBytes(options)
    // Counting mail takes time: what is named on the screen is checked against what is shown.
    let now = try shown.map(MasterFile.parse)
    kept += removable.filter { !ApplyTool.isThere($0, in: now) }
      .map { Kept(name: $0.name, code: "changed") }
    removable = removable.filter { ApplyTool.isThere($0, in: now) }
    guard !removable.isEmpty else {
      return report(options, removed: [], kept: kept, unchanged: unchanged)
    }
    let names = removable.map(\.name)
    let answer = dependencies.terminal.ask(screen(path, names, kept, options))?.lowercased()
    guard answer == "y" || answer == "yes" else {
      throw KitFailure(code: "declined", message: "not confirmed")
    }
    guard try ApplyTool.masterBytes(options) == shown else {
      throw KitFailure(code: "file_changed", message: "the master changed during the question")
    }
    var removed: [String] = []
    for removal in removable {
      let name = removal.name
      // Each removal looks again, so mail that came meanwhile still keeps its agent, and so
      // does an entry that is no longer the one the run added.
      if !ApplyTool.isThere(removal, in: try ApplyTool.masterBytes(options).map(MasterFile.parse)) {
        kept.append(Kept(name: name, code: "changed"))
      } else if let refusal = try await remove(
        name, extra: [], options: options, dependencies: dependencies)
      {
        kept.append(Kept(name: name, code: refusal.code))
      } else {
        removed.append(name)
      }
    }
    return report(options, removed: removed, kept: kept, unchanged: unchanged)
  }

  private static func remove(
    _ name: String, extra: [String], options: KitArguments, dependencies: KitDependencies
  ) async throws -> KitFailure? {
    var answered = dependencies
    answered.terminal = ApplyTool.Answered()
    var parsed = try KitArguments.parse(
      [name, "--json", "--settings-dir", options.settingsDir] + extra,
      environment: options.home.map { ["HOME": $0] } ?? [:], boolean: RemoveAgentTool.boolean)
    parsed.channelTimeoutSeconds = options.channelTimeoutSeconds
    return ApplyTool.refusal(of: try await RemoveAgentTool.run(parsed, dependencies: answered))
  }

  private static func screen(
    _ path: String, _ removable: [String], _ kept: [Kept], _ options: KitArguments
  ) -> String {
    var lines = [
      "Undo plan \(ApplyTool.printable(path))",
      "Take out of the mail settings in \(ApplyTool.printable(options.settingsDir)):",
    ]
    lines += removable.map { "  \(ApplyTool.printable($0))" }
    lines += kept.map { "Kept: \(ApplyTool.printable($0.name)) (\($0.code))" }
    lines += ["Their mailboxes and mail stay.", "Remove them? [y/N] "]
    return lines.joined(separator: "\n")
  }

  private static func report(
    _ options: KitArguments, removed: [String], kept: [Kept], unchanged: [String]
  ) -> KitResult {
    if options.json {
      return KitRender.document(
        [
          "removed": removed, "unchanged": unchanged,
          "kept": kept.map { ["name": $0.name, "code": $0.code] },
        ], status: .done)
    }
    let text =
      removed.map { "removed \($0)\n" }.joined() + unchanged.map { "unchanged \($0)\n" }.joined()
      + kept.map { "kept \($0.name): \($0.code)\n" }.joined()
    return KitResult(stdout: text, stderr: "", status: KitExit.done.rawValue)
  }
}
