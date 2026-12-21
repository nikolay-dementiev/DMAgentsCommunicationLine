import AgentMailShared
import Foundation

/// What `mail-settings apply` asks, from the master itself.
extension ApplyTool {
  static func screen(
    _ path: String, plan: ApplyPlan, pending: [Int], master: MasterFile?, options: KitArguments
  ) -> String {
    let folder = printable(options.settingsDir)
    var lines = ["Plan \(printable(path))"]
    if master == nil, plan.initializes {
      lines.append("The mail settings are created: \(folder)/\(MasterStore.masterName)")
    }
    guard !pending.isEmpty else {
      return lines.joined(separator: "\n") + "\nCreate them? [y/N] "
    }
    lines.append("Agents to add to the mail settings (\(folder)):")
    for add in pending.map({ plan.adds[$0] }) {
      let agent = "  \(printable(add.name)) (family \(printable(add.family))): "
      switch add.channel {
      case .file(let seat):
        let others = readers(of: seat.mailbox, but: add.name, plan, pending, master)
        lines.append(
          agent + "mailbox \(printable(seat.mailbox)), role \(printable(seat.role)); "
            + (others.isEmpty
              ? "no one else reads the file"
              : "the file is also read by: \(others.joined(separator: ", "))"))
      case .commline(let principal):
        lines.append(agent + "mails through commline as principal \(printable(principal.id))")
        lines.append("    token file \(printable(principal.tokenFile))")
        lines.append("    through the program \(printable(principal.binary))")
      }
      lines.append(
        "    state folder \(printable(add.stateDir)), script agents_settings_"
          + "\(printable(add.name)).sh")
      if let seat = add.fileSeat, seat.createsMailbox {
        lines.append("    new file: \(printable(seat.mailbox))")
      }
    }
    return lines.joined(separator: "\n") + "\nAdd them? [y/N] "
  }

  /// Who else is, or is about to be, on one mailbox file.
  private static func readers(
    of mailbox: String, but name: String, _ plan: ApplyPlan, _ pending: [Int], _ master: MasterFile?
  ) -> [String] {
    let there = (master?.agents.values ?? [:].values).filter { agent in
      agent.file.map { AgentOwnership.samePath($0.mailbox, mailbox) } ?? false
    }.map(\.name)
    let coming = pending.compactMap { index -> String? in
      let add = plan.adds[index]
      guard let seat = add.fileSeat, AgentOwnership.samePath(seat.mailbox, mailbox) else {
        return nil
      }
      return add.name
    }
    return Set(there + coming).subtracting([name]).sorted().map(printable)
  }

  /// Controls, direction marks and line separators are written out, so that no text from a file
  /// can repaint the screen.
  private static func printable(_ text: String) -> String {
    text.unicodeScalars.reduce(into: "") { out, scalar in
      switch scalar.value {
      case 0..<0x20, 0x7F...0x9F, 0x200E, 0x200F, 0x2028...0x202E, 0x2066...0x2069:
        out += "\\u{" + String(scalar.value, radix: 16) + "}"
      default:
        out.unicodeScalars.append(scalar)
      }
    }
  }
}
