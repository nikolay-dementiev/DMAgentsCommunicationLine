import Foundation

/// Turns answers and what discovery found into a plan, or says every check that failed.
public struct SetupPlanner {
  private let home: URL
  private let discovery: DiscoveryReport
  private let files: any FileProbe
  private let tracking: (any TrackingProbe)?
  private let moved: Set<ClientID>

  public init(
    home: URL, discovery: DiscoveryReport, files: any FileProbe = DiskFileProbe(),
    tracking: (any TrackingProbe)? = nil, moved: Set<ClientID> = []
  ) {
    self.moved = moved
    self.tracking = tracking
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
    let linked = try links(answers)
    return SetupPlan(
      answers: String(decoding: data, as: UTF8.self), answersSHA256: PlanSteps.hex(data),
      platform: discovery.platform,
      commline: discovery.commline.state, masterSHA256: masterHash,
      steps: try PlanSteps(home: home, discovery: discovery, files: files)
        .steps(answers, seats: seats),
      links: linked.links,
      access: PlanAccess(discovery: discovery).access(answers, seats: seats, existing: existing),
      notes: notes(answers, seats: seats) + linked.notes,
      commandsForYou: ["commline setup apply --plan \(Self.quoted(planPath))"])
  }

  /// How each note on an instruction file begins. `apply` does not compare these notes: it changes
  /// no such file.
  static let linkNote = "Instruction file of "
  static let hookNote = "Hook of "

  /// The files `setup link` adds to, and what it would not accept of them as they are now.
  private func links(_ answers: SetupAnswers) throws -> (links: [SetupPlan.Link], notes: [String]) {
    let target = LinkTarget(home: home, files: files, tracking: tracking)
    var links: [SetupPlan.Link] = []
    var notes: [String] = []
    for agent in answers.groups.flatMap(\.agents) {
      guard let file = agent.instructionFile else { continue }
      let path = URL(fileURLWithPath: file).standardizedFileURL.path
      var problem: (why: String, wayOut: String)?
      do {
        if try target.read(path)?.range(of: Data(MailBlock.begin.utf8)) != nil {
          problem = ("it already holds a mail section", "remove that section, or name another file")
        }
      } catch let refusal as LinkTarget.Refusal {
        problem = (refusal.reason, refusal.wayOut)
      }
      if let problem {
        notes.append(
          "\(Self.linkNote)\(agent.name): \(path): \(problem.why). `commline setup link` will refuse "
            + "it: \(problem.wayOut), before `setup apply`.")
      }
      links.append(.init(agent: agent.name, kind: .instruction, path: path))
    }
    let setup = HookSetup(home: home, files: files, moved: moved)
    let asking = answers.groups.flatMap(\.agents).filter(\.hook)
    for agent in asking {
      let client = HookSetup.client(agent.client)
      let path = client.map(setup.path(of:))
      if let problem = setup.problem(of: agent, among: asking) {
        notes.append(
          "\(Self.hookNote)\(agent.name): \(path.map { $0 + ": " } ?? "")\(problem.why). "
            + "`commline setup link` will refuse it: \(problem.wayOut).")
      }
      if let path { links.append(.init(agent: agent.name, kind: .hook, path: path)) }
    }
    return (links, notes)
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
    notes.append(
      agents.contains { $0.instructionFile != nil }
        ? "`setup apply` changes no instruction file; `commline setup link` adds the mail section "
          + "after it."
        : "No instruction file is changed: the answers name none.")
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
