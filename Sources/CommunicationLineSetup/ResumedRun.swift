import Foundation

/// A plan that was run in part. It is made again from the machine as it was before the run, so
/// that only what someone else changed shows.
public struct ResumedRun: Sendable {
  private let saved: SavedPlan
  private let journal: ApplyJournal.State

  public init(saved: SavedPlan, journal: ApplyJournal.State) {
    self.saved = saved
    self.journal = journal
  }

  private var started: [SavedPlan.Step] { saved.steps.filter { journal.started.contains($0.id) } }

  private func mailSteps(_ command: String) -> [[String]] {
    started.filter { $0.program == "mail-settings" && $0.arguments.first == command }
      .map(\.arguments)
  }

  /// What discovery would have found without the agents, the master and the programs of this run.
  public func asBefore(_ report: DiscoveryReport) -> DiscoveryReport {
    let made = Set(mailSteps("add-agent").compactMap { $0.dropFirst().first })
    let installed = started.contains {
      $0.program == "commline" && $0.arguments.contains("--mail-only")
    }
    let kit = report.mailKit
    return DiscoveryReport(
      platform: report.platform, commline: report.commline,
      mailKit: MailKitFinding(
        state: installed ? .absent : kit.state,
        master: mailSteps("init").isEmpty ? kit.master : .absent,
        agents: kit.agents.filter { !made.contains($0.name) }, masterPath: kit.masterPath),
      clients: report.clients, sharedFiles: report.sharedFiles, mailboxes: report.mailboxes,
      truncated: report.truncated, unknown: report.unknown)
  }

  /// The file system without the mailboxes this run created.
  public func files(_ files: any FileProbe) -> any FileProbe {
    let created = mailSteps("add-agent").compactMap { arguments -> String? in
      guard arguments.contains("--create-mailbox"),
        let option = arguments.firstIndex(of: "--mailbox")
      else { return nil }
      return arguments.dropFirst(option + 1).first
    }
    return Hidden(paths: Set(created), inner: files)
  }

  /// The files that are not as the plan or a done step left them, sorted. A step that was cut off
  /// may have left anything; the program that runs it again checks what is there.
  public func changedFiles(_ files: any FileProbe) -> [String] {
    let cut = Set(started.filter { !journal.done.contains($0.id) }.flatMap(\.writes).map(\.path))
    var expected: [String: String?] = [:]
    for write in saved.steps.flatMap(\.writes) where expected[write.path] == nil {
      expected[write.path] = .some(journal.after[write.path] ?? write.before)
    }
    return expected.filter { path, hash in
      guard !cut.contains(path) else { return false }
      // A file that cannot be read is not known to be as it was.
      do { return try Self.hash(of: path, files: files) != hash } catch { return true }
    }.map(\.key).sorted()
  }

  public static func hash(of path: String, files: any FileProbe) throws -> String? {
    guard files.kind(of: path) != .absent else { return nil }
    return PlanSteps.hex(try files.contents(of: path, limit: 8 << 20))
  }
}

private struct Hidden: FileProbe {
  let paths: Set<String>
  let inner: any FileProbe

  func kind(of path: String) -> FileKind {
    paths.contains(path) ? .absent : inner.kind(of: path)
  }

  func entries(of path: String) throws -> [String] { try inner.entries(of: path) }

  func contents(of path: String, limit: Int) throws -> Data {
    try inner.contents(of: path, limit: limit)
  }
}
