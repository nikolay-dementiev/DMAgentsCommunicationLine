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

  let agents: [Agent]
  /// Records that could not be read, with why.
  let unreadable: [String]

  static func read(home: URL) throws -> DoctorRecords {
    let folder = ApplyJournal.url("x", home: home).deletingLastPathComponent()
    guard FileManager.default.fileExists(atPath: folder.path) else {
      return DoctorRecords(agents: [], unreadable: [])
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
    for (_, record) in dated.sorted(by: { $0.0 < $1.0 }) {
      do {
        for agent in try agents(of: record, home: home) {
          if byName[agent.name] == nil { order.append(agent.name) }
          byName[agent.name] = agent
        }
      } catch {
        unreadable.append("\(record.path): \(error)")
      }
    }
    return DoctorRecords(agents: order.compactMap { byName[$0] }, unreadable: unreadable)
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
