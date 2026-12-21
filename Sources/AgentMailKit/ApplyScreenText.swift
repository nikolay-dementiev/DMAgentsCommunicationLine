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
      let there = (master?.agents.values ?? [:].values).filter { agent in
        agent.file.map { AgentOwnership.samePath($0.mailbox, add.mailbox) } ?? false
      }.map(\.name)
      let coming = pending.map { plan.adds[$0] }.filter {
        $0.name != add.name && AgentOwnership.samePath($0.mailbox, add.mailbox)
      }.map(\.name)
      let readers = Set(there + coming).subtracting([add.name]).sorted().map(printable)
      lines.append(
        "  \(printable(add.name)) (family \(printable(add.family))): mailbox "
          + "\(printable(add.mailbox)), role \(printable(add.role)); "
          + (readers.isEmpty
            ? "no one else reads the file"
            : "the file is also read by: \(readers.joined(separator: ", "))"))
      lines.append(
        "    state folder \(printable(add.stateDir)), script agents_settings_"
          + "\(printable(add.name)).sh")
      if add.createsMailbox { lines.append("    new file: \(printable(add.mailbox))") }
    }
    return lines.joined(separator: "\n") + "\nAdd them? [y/N] "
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
