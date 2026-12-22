import CommunicationLineInstall
import Foundation

/// What the runs of `setup` recorded as set up: one entry per agent, from the newest record that
/// names it.
struct DoctorRecords {
  struct Agent: Equatable {
    let name: String
    let group: String
    let answers: SetupAnswers.Agent
    /// The kept copy of its plan.
    let plan: String
    let steps: [SavedPlan.Step]
    /// The principal apply made, for an agent on commline.
    let principal: String?
    let onFile: Bool
    let link: LinkJournal.State
    let hooks: LinkJournal.State
    let applied: ApplyJournal.State
  }

  /// A record whose agents are not judged one by one: the run is the thing to mend.
  struct Unfinished {
    let plan: String
    let groups: String
    let partlyUndone: Bool
    let names: Set<String>
  }

  let agents: [Agent]
  let unfinished: [Unfinished]
  /// Records that could not be read, with why.
  let unreadable: [String]

  static func read(home: URL) throws -> DoctorRecords {
    let folder = ApplyJournal.url("x", home: home).deletingLastPathComponent()
    guard FileManager.default.fileExists(atPath: folder.path) else {
      return DoctorRecords(agents: [], unfinished: [], unreadable: [])
    }
    let records = try FileManager.default.contentsOfDirectory(atPath: folder.path)
      .filter { $0.range(of: #"^[0-9a-f]{64}\.jsonl$"#, options: .regularExpression) != nil }
      .map { folder.appendingPathComponent($0) }
    var dated: [(Date, URL)] = []
    for record in records {
      let attributes = try FileManager.default.attributesOfItem(atPath: record.path)
      dated.append((attributes[.modificationDate] as? Date ?? .distantPast, record))
    }
    var byName: [String: Agent] = [:]
    var order: [String] = []
    var unreadable: [String] = []
    var unfinished: [Unfinished] = []
    for (_, record) in dated.sorted(by: { $0.0 < $1.0 }) {
      do {
        let found = try agents(of: record, home: home)
        if let first = found.first, !first.applied.finished || !first.applied.undone.isEmpty {
          let names = Set(found.map(\.name))
          order.removeAll { names.contains($0) }
          for name in names { byName[name] = nil }
          unfinished.append(
            .init(
              plan: first.plan,
              groups: Set(found.map(\.group)).sorted().joined(separator: ", "),
              partlyUndone: !first.applied.undone.isEmpty, names: names))
          continue
        }
        // A later run of the same agents that finished replaces one that stopped or was undone.
        let replaced = Set(found.map(\.name))
        unfinished.removeAll { $0.names.isSubset(of: replaced) }
        for agent in found {
          if byName[agent.name] == nil { order.append(agent.name) }
          byName[agent.name] = agent
        }
      } catch {
        unreadable.append("\(record.path): \(error)")
      }
    }
    return DoctorRecords(
      agents: order.compactMap { byName[$0] }, unfinished: unfinished, unreadable: unreadable)
  }

  private static func agents(of record: URL, home: URL) throws -> [Agent] {
    let copy = record.deletingPathExtension().appendingPathExtension("plan.json")
    let saved = try SavedPlan(try Data(contentsOf: copy))
    let answers = try SetupAnswers.parse(saved.answers)
    let applied = try ApplyJournal.snapshot(planSHA256: saved.sha256, home: home)
    let link = try LinkJournal.snapshot(planSHA256: saved.sha256, home: home)
    let hooks = try LinkJournal.snapshot(planSHA256: saved.sha256, home: home, kind: "hook")
    let onFile = Set(MailboxSeats(answers).boxes.flatMap(\.seats).map(\.agent.name))
    return answers.groups.flatMap { group in
      group.agents.map { agent in
        let added = saved.steps.first {
          $0.arguments.starts(with: ["agent", "add"])
            && ApplyStoreSteps.value("--name", $0.arguments) == agent.name
        }
        return Agent(
          name: agent.name, group: group.name, answers: agent, plan: copy.path,
          steps: saved.steps, principal: added.flatMap { applied.made[$0.id] },
          onFile: onFile.contains(agent.name), link: link, hooks: hooks, applied: applied)
      }
    }
  }
}
