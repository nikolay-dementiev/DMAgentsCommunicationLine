import CommunicationLineInstall
import Foundation

/// Every reason this machine cannot take these answers, all of them at once.
struct PlanChecks {
  let home: URL
  let discovery: DiscoveryReport
  let files: any FileProbe

  func failures(
    _ answers: SetupAnswers, seats: MailboxSeats, existing: ExistingAccess
  ) -> [CheckFailure] {
    var found: [CheckFailure] = []
    func fail(_ code: CheckFailure.Code, _ field: String, _ reason: String) {
      found.append(CheckFailure(code: code, field: field, reason: reason))
    }
    if !discovery.platform.supported {
      fail(.platformUnsupported, "platform", "commline and the mail programs need macOS 26")
    }
    if discovery.commline.state == .unknown {
      fail(.commlineUnreadable, "commline", "its state is not known; see setup discover")
    }
    if [.invalid, .unknownVersion, .unknown].contains(discovery.mailKit.master) {
      fail(.masterUnreadable, "mail_kit", "the mail master cannot be read; see setup discover")
    }
    if discovery.truncated {
      fail(.discoveryTruncated, "projects", "too many files to look through; name fewer folders")
    }
    if answers.channel == .commline { checkService(fail: fail) }
    for group in answers.groups {
      for agent in group.agents {
        check(agent, fail: fail)
        if existing.members.contains(where: {
          $0.family == group.name && $0.name.lowercased() == agent.name.lowercased()
        }) {
          fail(.agentExists, agent.name, "is a principal of the store already")
        }
      }
    }
    for (index, mailbox) in answers.mailboxes.enumerated() where mailbox.use == .register {
      check(mailbox, at: "mailboxes[\(index)]", fail: fail)
    }
    checkInstructionFiles(answers, fail: fail)
    check(seats, fail: fail)
    checkCommandFiles(answers, seats: seats, fail: fail)
    for group in seats.homeless {
      fail(.mailboxFolderNeeded, "mailbox_folder", "group \(group) has no mailbox file to use")
    }
    return found
  }

  private typealias Fail = (CheckFailure.Code, String, String) -> Void

  /// What the service of this account means for agents that are to use commline.
  private func checkService(fail: Fail) {
    switch discovery.commline.state {
    case .otherHome:
      fail(
        .commlineOtherHome, "commline",
        "commline of this account runs in another home folder and only one can run; "
          + "use the file channel, or set up that home")
    // A stopped service cannot be asked what it grants, and starting it puts that in force.
    case .stopped, .absent:
      if files.kind(of: HostLayout(home: home).databaseURL.path) != .absent {
        fail(.commlineUnreadable, "commline", "its store is there; start it so its rights are seen")
      }
    // Its rights can be asked, or the unknown state is refused already.
    case .running, .unknown:
      break
    }
  }

  private func check(_ agent: SetupAnswers.Agent, fail: Fail) {
    let others = discovery.mailKit.agents
    if others.contains(where: { $0.name.lowercased() == agent.name.lowercased() }) {
      fail(.agentExists, agent.name, "is an agent of the mail master already")
    }
    let state = home.appendingPathComponent(".local/state/agent-mail/\(agent.name)").path
    if others.contains(where: { $0.stateFolder == state }) {
      fail(.stateFolderTaken, agent.name, "another agent keeps its read position in \(state)")
    }
    if let file = agent.instructionFile {
      switch files.kind(of: file) {
      case .file, .absent: break
      default: fail(.instructionFileLinked, agent.name, "\(file) is not a plain file")
      }
    }
  }

  private func check(_ mailbox: SetupAnswers.Mailbox, at field: String, fail: Fail) {
    let path = URL(fileURLWithPath: mailbox.path).path
    guard let found = discovery.mailboxes.first(where: { $0.path == path }),
      found.format != .unsupported
    else {
      let reason = discovery.mailboxes.first { $0.path == path }?.reason
      return fail(.mailboxUnsupported, field, reason ?? "was not looked at")
    }
    let holders = holders(of: path)
    if holders.contains(where: { $0.family != mailbox.group }) {
      fail(.mailboxOfAnotherGroup, field, "agents of another group read this file")
    }
  }

  private func holders(of path: String) -> [MailAgentFinding] {
    let key = FileKey.of(path)
    return discovery.mailKit.agents.filter { $0.mailbox.map(FileKey.of) == key }
  }

  private func check(_ seats: MailboxSeats, fail: Fail) {
    // The read position of a role is a file next to the mailbox, whatever the group.
    func cursor(_ path: String, _ role: String) -> String {
      FileKey.of((path as NSString).deletingLastPathComponent) + "/" + role.lowercased()
    }
    var cursors = Set(
      discovery.mailKit.agents.compactMap { agent in
        agent.mailbox.flatMap { path in agent.role.map { cursor(path, $0) } }
      })
    var mailboxes: Set<String> = []
    for box in seats.boxes {
      if !mailboxes.insert(FileKey.of(box.path)).inserted {
        fail(.mailboxNamedTwice, box.source, "\(box.path) is named more than once")
      }
      for seat in box.seats where !cursors.insert(cursor(box.path, seat.role)).inserted {
        fail(.roleTaken, seat.agent.name, "the role \(seat.role) is in use beside \(box.path)")
      }
      if box.creates, files.kind(of: box.path) != .absent {
        fail(.mailboxUnsupported, box.source, "\(box.path) is there; name it in mailboxes")
      }
    }
  }

  /// Each section names one agent, so two agents cannot share a file.
  private func checkInstructionFiles(_ answers: SetupAnswers, fail: Fail) {
    var taken: Set<String> = []
    for agent in answers.groups.flatMap(\.agents) {
      if let file = agent.instructionFile,
        !taken.insert(FileKey.of(URL(fileURLWithPath: file).standardizedFileURL.path)).inserted
      {
        fail(.instructionFileShared, agent.name, "\(file) is named by another agent")
      }
    }
  }

  private func checkCommandFiles(_ answers: SetupAnswers, seats: MailboxSeats, fail: Fail) {
    let onFile = Set(seats.boxes.flatMap(\.seats).map(\.agent.name))
    var taken: Set<String> = []
    for agent in answers.groups.flatMap(\.agents)
    where agent.client == .claudeCode && !onFile.contains(agent.name) {
      let file = AgentSetup.commandFile(named: agent.name, in: HostLayout(home: home)).path
      if !taken.insert(file).inserted || files.kind(of: file) != .absent {
        fail(.commandFileExists, agent.name, "\(file) is taken")
      }
    }
  }
}
