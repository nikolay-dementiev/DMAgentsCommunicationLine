import CommunicationLineInstall
import Foundation

/// Every reason this machine cannot take these answers, all of them at once.
struct PlanChecks {
  let home: URL
  let discovery: DiscoveryReport
  let files: any FileProbe

  func failures(_ answers: SetupAnswers, seats: MailboxSeats) -> [CheckFailure] {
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
    for group in answers.groups {
      for agent in group.agents { check(agent, fail: fail) }
    }
    for (index, mailbox) in answers.mailboxes.enumerated() where mailbox.use == .register {
      check(mailbox, at: "mailboxes[\(index)]", fail: fail)
    }
    for box in seats.boxes { check(box, fail: fail) }
    for group in seats.homeless {
      fail(.mailboxFolderNeeded, "mailbox_folder", "group \(group) has no mailbox file to use")
    }
    return found
  }

  private typealias Fail = (CheckFailure.Code, String, String) -> Void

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
    let holders = discovery.mailKit.agents.filter { $0.mailbox == path }
    if holders.contains(where: { $0.family != mailbox.group }) {
      fail(.mailboxOfAnotherGroup, field, "agents of another group read this file")
    }
  }

  private func check(_ box: MailboxSeats.Box, fail: Fail) {
    var roles = Set(discovery.mailKit.agents.filter { $0.mailbox == box.path }.compactMap(\.role))
    for seat in box.seats where !roles.insert(seat.role).inserted {
      fail(.roleTaken, seat.agent.name, "the role \(seat.role) is in use on \(box.path)")
    }
    if box.creates, files.kind(of: box.path) != .absent {
      fail(.mailboxUnsupported, box.source, "\(box.path) is there; name it in mailboxes")
    }
  }
}
