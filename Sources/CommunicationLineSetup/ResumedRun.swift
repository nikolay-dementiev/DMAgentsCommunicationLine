import CommunicationLineInstall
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

  private func commlineSteps(_ words: [String]) -> [[String]] {
    started.filter { $0.program == "commline" && $0.arguments.starts(with: words) }
      .map(\.arguments)
  }

  private var installedService: Bool {
    commlineSteps(["install"]).contains { !$0.contains("--mail-only") }
  }

  /// The rights of the store without the agents, grants and rules this run made.
  public func asBefore(_ held: ExistingAccess) -> ExistingAccess {
    let made = Set(
      commlineSteps(["agent", "add"]).map {
        ExistingAccess.Member(
          family: ApplyStoreSteps.value("--family", $0), name: ApplyStoreSteps.value("--name", $0))
      })
    let families = Dictionary(
      made.map { ($0.name, $0.family) }, uniquingKeysWith: { first, _ in first })
    // Only the grants of this run's steps; a right someone else gave stays in sight.
    func name(_ option: String, _ words: [String]) -> String? {
      guard let value = ApplyStoreSteps.option(option, words) else { return nil }
      let agent = String(value.dropFirst("<principal:".count).dropLast())
      return families[agent].map { $0 + "/" + agent }
    }
    let grants = Set(
      commlineSteps(["grant", "add"]).map {
        [
          name("--reader-principal", $0) ?? "",
          name("--target-principal", $0) ?? ApplyStoreSteps.value("--target-family", $0),
        ]
      })
    let rules = Set(
      commlineSteps(["rule", "add"]).filter { $0.count > 3 }.map { $0[2] + ">" + $0[3] })
    return ExistingAccess(
      grants: held.grants.filter { !grants.contains([$0.reader, $0.target ?? ""]) },
      rules: held.rules.filter {
        let rule = $0.from + ">" + $0.to
        return !rules.contains(rule) || saved.heldRules.contains(rule)
      },
      members: held.members.filter { !made.contains($0) })
  }

  private func mailSteps(_ command: String) -> [[String]] {
    started.filter { $0.program == "mail-settings" && $0.arguments.first == command }
      .map(\.arguments)
  }

  /// What discovery would have found without the agents, the master, the programs and the service
  /// of this run.
  public func asBefore(_ report: DiscoveryReport) -> DiscoveryReport {
    let made = Set(mailSteps("add-agent").compactMap { $0.dropFirst().first })
    let installed = started.contains {
      $0.program == "commline" && $0.arguments.contains("--mail-only")
    }
    let kit = report.mailKit
    var commline = report.commline
    // A service that another home started meanwhile is not the work of this run.
    if installedService, report.commline.state != .otherHome,
      let before = CommlineFinding.State(rawValue: saved.commline)
    {
      commline = CommlineFinding(
        state: before, binary: commline.binary, store: commline.store,
        ownerTokenPresent: commline.ownerTokenPresent)
    }
    return DiscoveryReport(
      platform: report.platform, commline: commline,
      mailKit: MailKitFinding(
        state: installed ? .absent : kit.state,
        master: mailSteps("init").isEmpty ? kit.master : .absent,
        agents: kit.agents.filter { !made.contains($0.name) }, masterPath: kit.masterPath),
      clients: report.clients, sharedFiles: report.sharedFiles, mailboxes: report.mailboxes,
      truncated: report.truncated, unknown: report.unknown)
  }

  /// The file system without the files this run created.
  public func files(_ files: any FileProbe, home: URL) -> any FileProbe {
    // Files that were not there and that the steps of commline write.
    let written = started.filter { $0.program == "commline" }.flatMap(\.writes)
      .filter { $0.before == nil }.map(\.path)
    // The install also makes the store, whose rights the plan could not have seen.
    let store =
      installedService && saved.commline != "running"
      ? [HostLayout(home: home).databaseURL.path] : []
    let created = mailSteps("add-agent").compactMap { arguments -> String? in
      guard arguments.contains("--create-mailbox"),
        let option = arguments.firstIndex(of: "--mailbox")
      else { return nil }
      return arguments.dropFirst(option + 1).first
    }
    return Hidden(paths: Set(created + written + store), inner: files)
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
