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
    all += seats.boxes.flatMap(earlier)
    all += families(answers, seats: seats, existing: existing)
    all += held(existing, answers: answers)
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

  /// An agent that joins a file reads what is in it, also mail of addresses no agent here holds.
  private func earlier(_ box: MailboxSeats.Box) -> [SetupPlan.Access] {
    let key = FileKey.of(box.path)
    guard !box.creates,
      let found = discovery.mailboxes.first(where: { FileKey.of($0.path) == key }),
      found.entries > 0 || !found.addresses.isEmpty
    else { return [] }
    let shown = 20
    var addresses = found.addresses.prefix(shown).joined(separator: ", ")
    if found.addresses.count > shown { addresses += " and \(found.addresses.count - shown) more" }
    return box.seats.map {
      .init(
        kind: .mailboxReader, who: $0.agent.name,
        whose: "all mail in \(box.path) (\(addresses))", source: box.source)
    }
  }

  /// Agents of one family write to each other without any rule.
  private func families(
    _ answers: SetupAnswers, seats: MailboxSeats, existing: ExistingAccess
  ) -> [SetupPlan.Access] {
    let onFile = Set(seats.boxes.flatMap(\.seats).map(\.agent.name))
    return answers.groups.enumerated().compactMap { index, group in
      let new = group.agents.filter { !onFile.contains($0.name) }.count
      let there = existing.members.filter { $0.family == group.name }.count
      guard answers.channel == .commline, new > 0, new + there > 1 else { return nil }
      return .init(
        kind: .sendRule, who: "family " + group.name, whose: "family " + group.name,
        source: "groups[\(index)]")
    }
  }

  private func held(_ existing: ExistingAccess, answers: SetupAnswers) -> [SetupPlan.Access] {
    let groups = Set(answers.groups.map(\.name))
    // The families whose mail reaches a group, and those a group's mail reaches.
    let rules =
      existing.rules.map { ($0.from, $0.to) }
      + answers.sendsAcross.map { ($0.fromGroup, $0.toGroup) }
    let inbound = groups.union(rules.filter { groups.contains($0.1) }.map(\.0))
    let outbound = Set(rules.filter { groups.contains($0.0) }.map(\.1))
    func named(_ kind: String, _ value: String?) -> String {
      switch kind {
      case "family": "family " + (value ?? "")
      case "principal": value ?? ""
      default: "everyone"
      }
    }
    let grants = existing.grants.filter { grant in
      if grant.readerKind == "family", groups.contains(grant.reader) { return true }
      switch grant.targetKind {
      case "global": return true
      case "family": return inbound.contains(grant.target ?? "")
      default:
        let family = grant.targetFamily ?? ""
        return inbound.contains(family) || outbound.contains(family)
      }
    }.map {
      SetupPlan.Access(
        kind: .grant, who: named($0.readerKind, $0.reader),
        whose: named($0.targetKind, $0.target), source: "existing")
    }
    let held = existing.rules.filter { groups.contains($0.from) || groups.contains($0.to) }.map {
      SetupPlan.Access(
        kind: .sendRule, who: "family " + $0.from, whose: "family " + $0.to, source: "existing")
    }
    // A family writes to itself, so those already in it and the new agents reach each other.
    let members = existing.members.filter { groups.contains($0.family) }.map {
      SetupPlan.Access(
        kind: .sendRule, who: $0.family + "/" + $0.name, whose: "family " + $0.family,
        source: "existing")
    }
    return grants + held + members
  }
}
