import Foundation

/// Turns answers and what discovery found into a plan, or says every check that failed.
public struct SetupPlanner {
  private let home: URL
  private let discovery: DiscoveryReport
  private let files: any FileProbe

  public init(home: URL, discovery: DiscoveryReport, files: any FileProbe = DiskFileProbe()) {
    self.home = home.standardizedFileURL
    self.discovery = discovery
    self.files = files
  }

  public func plan(
    _ answers: SetupAnswers, data: Data, existing: ExistingAccess, planPath: String
  ) throws -> SetupPlan {
    let seats = MailboxSeats(answers)
    let failures = PlanChecks(home: home, discovery: discovery, files: files)
      .failures(answers, seats: seats, existing: existing)
    guard failures.isEmpty else { throw PlanRefused(failures: failures) }
    let master = discovery.mailKit.masterPath
    let masterHash =
      discovery.mailKit.master == .absent
      ? nil : PlanSteps.hex(try files.contents(of: master, limit: 1 << 20))
    return SetupPlan(
      answers: String(decoding: data, as: UTF8.self), answersSHA256: PlanSteps.hex(data),
      platform: discovery.platform,
      commline: discovery.commline.state, masterSHA256: masterHash,
      steps: try PlanSteps(home: home, discovery: discovery, files: files)
        .steps(answers, seats: seats),
      links: try links(answers),
      access: PlanAccess(discovery: discovery).access(answers, seats: seats, existing: existing),
      notes: notes(answers, seats: seats),
      commandsForYou: ["commline setup apply --plan \(Self.quoted(planPath))"])
  }

  /// The files `setup link` adds to, as they are now.
  private func links(_ answers: SetupAnswers) throws -> [SetupPlan.Link] {
    try answers.groups.flatMap(\.agents).compactMap { agent in
      try agent.instructionFile.map { file in
        let path = URL(fileURLWithPath: file).standardizedFileURL.path
        let before =
          files.kind(of: path) == .absent
          ? nil : PlanSteps.hex(try files.contents(of: path, limit: 1 << 20))
        return SetupPlan.Link(agent: agent.name, kind: .instruction, path: path, before: before)
      }
    }
  }

  private func notes(_ answers: SetupAnswers, seats: MailboxSeats) -> [String] {
    var notes: [String] = []
    let agents = answers.groups.flatMap(\.agents)
    if !seats.boxes.isEmpty {
      notes.append(
        "A mailbox is a file: every process of this account can read it, and an agent that joins "
          + "one reads its old entries too.")
    }
    if seats.boxes.flatMap(\.seats).count < agents.count {
      notes.append(
        "No observer token is set up, so mail-wake and mail-status see less of commline mail.")
    }
    for case .group(let group) in answers.reads.map(\.target) {
      notes.append(
        "A read of group \(group) is a grant on the whole family: agents that join it later are read "
          + "too.")
    }
    notes += agents.filter { $0.client != .claudeCode }.map {
      "\($0.name): no mail command is written for \($0.client.rawValue)."
    }
    if answers.roundTrip {
      notes.append("round_trip is not done by this plan: no test mail is sent.")
    }
    if answers.channel == .commline, discovery.commline.state != .running {
      notes.append(
        "Installing commline places the mail programs too. Mail programs installed by hand are "
          + "copied aside and then replaced.")
    }
    notes.append("No instruction file is changed by this plan.")
    return notes
  }

  /// The person pastes the command into a shell.
  private static func quoted(_ path: String) -> String {
    let plain = path.allSatisfy {
      $0.isASCII && ($0.isLetter || $0.isNumber || "/._-".contains($0))
    }
    return plain ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
}
