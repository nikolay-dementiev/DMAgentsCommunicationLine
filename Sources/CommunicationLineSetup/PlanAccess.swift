/// Every new right to read or send, and every right that is there already and reaches a new agent.
struct PlanAccess {
  let discovery: DiscoveryReport

  func access(
    _ answers: SetupAnswers, seats: MailboxSeats, existing: ExistingAccess
  ) -> [SetupPlan.Access] {
    var all: [SetupPlan.Access] = []
    for (index, read) in answers.reads.enumerated() {
      let targets: [String]
      switch read.target {
      case .agent(let agent): targets = [agent]
      case .group(let group):
        // The grant is on the family: everyone in it now, and whoever joins it.
        targets =
          ["family " + group]
          + existing.members.filter { $0.family == group }.map { $0.family + "/" + $0.name }
          + (answers.groups.first { $0.name == group }?.agents.map(\.name) ?? [])
      }
      all += targets.filter { $0 != read.reader }.map {
        .init(kind: .grant, who: read.reader, whose: $0, source: "reads[\(index)]")
      }
    }
    all += answers.sendsAcross.enumerated().map {
      .init(
        kind: .sendRule, who: "family " + $0.element.fromGroup,
        whose: "family " + $0.element.toGroup, source: "sends_across[\($0.offset)]")
    }
    all += seats.boxes.flatMap(shared)
    all += held(existing, groups: Set(answers.groups.map(\.name)))
    var seen: Set<SetupPlan.Access> = []
    return all.filter { seen.insert($0).inserted }
  }

  /// A file is read whole by everyone on it.
  private func shared(_ box: MailboxSeats.Box) -> [SetupPlan.Access] {
    let new = box.seats.map(\.agent.name)
    let key = FileKey.of(box.path)
    let all =
      new + discovery.mailKit.agents.filter { $0.mailbox.map(FileKey.of) == key }.map(\.name)
    return all.flatMap { reader in
      all.filter { $0 != reader && (new.contains(reader) || new.contains($0)) }.map {
        .init(kind: .mailboxReader, who: reader, whose: $0, source: box.source)
      }
    }
  }

  private func held(_ existing: ExistingAccess, groups: Set<String>) -> [SetupPlan.Access] {
    func named(_ kind: String, _ value: String?) -> String {
      switch kind {
      case "family": "family " + (value ?? "")
      case "principal": value ?? ""
      default: "everyone"
      }
    }
    func ours(_ kind: String, _ value: String?) -> Bool {
      kind == "family" && groups.contains(value ?? "")
    }
    let grants = existing.grants.filter {
      $0.targetKind == "global" || ours($0.targetKind, $0.target) || ours($0.readerKind, $0.reader)
    }.map {
      SetupPlan.Access(
        kind: .grant, who: named($0.readerKind, $0.reader),
        whose: named($0.targetKind, $0.target), source: "existing")
    }
    let rules = existing.rules.filter { groups.contains($0.from) || groups.contains($0.to) }.map {
      SetupPlan.Access(
        kind: .sendRule, who: "family " + $0.from, whose: "family " + $0.to, source: "existing")
    }
    // A family writes to itself, so those already in it and the new agents reach each other.
    let members = existing.members.filter { groups.contains($0.family) }.map {
      SetupPlan.Access(
        kind: .sendRule, who: $0.family + "/" + $0.name, whose: "family " + $0.family,
        source: "existing")
    }
    return grants + rules + members
  }
}
