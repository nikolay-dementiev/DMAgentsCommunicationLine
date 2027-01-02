import CommunicationLineInstall
import Foundation

/// A Codex agent on commline: whether its sandbox lets it reach the service.
extension Doctor {
  func codex(_ agent: DoctorRecords.Agent, principal: String) -> DoctorCheck {
    let id = "agent.codex"
    let name = agent.name
    guard !moved.contains(.codex) else {
      return .notChecked(id, name, "the configuration folder of Codex was moved")
    }
    let link = layout.agentEntryLink.path
    guard CodexLink.canName(link) else {
      return .notChecked(id, name, "a rule of Codex cannot name a path that needs quoting: \(link)")
    }
    let access = CodexLink.access(home: layout.home, agent: name, principal: principal)
    let blocked = "Codex blocks the connection: "
    let mend = setupCommand(["link", "--plan", agent.plan])
    // A link that cannot be read is not the one setup made.
    let leads = try? FileManager.default.destinationOfSymbolicLink(atPath: link)
    guard leads == layout.agentEntryBinary.path else {
      let absent = files.kind(of: link) == .absent
      return .problem(
        id, name, blocked + (absent ? "the link \(link) is gone" : "\(link) is not setup's link"),
        fix: absent ? mend : [], look: absent ? "" : "move it aside and run setup link again")
    }
    guard files.kind(of: access.rulePath) != .absent else {
      return .problem(id, name, blocked + "there is no rule \(access.rulePath)", fix: mend)
    }
    do {
      let found = try files.contents(of: access.rulePath, limit: 1 << 16)
      guard try found == access.rule() else {
        return .problem(
          id, name, blocked + "the rule \(access.rulePath) is not as it was made",
          look: "if you did not mean to change it, move it aside and run setup link again")
      }
    } catch {
      return .problem(
        id, name, blocked + "the rule cannot be read: \(error)", look: "see \(access.rulePath)")
    }
    return .ok(id, name, "its rule for the sandbox")
  }
}
