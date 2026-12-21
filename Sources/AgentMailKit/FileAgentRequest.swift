import AgentMailDomain
import AgentMailShared
import Foundation

/// The master entry of a file agent, and the rules that keep it off mail that is not its own. The
/// mailbox is never opened for writing.
enum FileAgentRequest {
  static func make(_ name: String, family: String, options: KitArguments, master: MasterFile) throws
    -> AddAgentTool.Request
  {
    guard let mailbox = options.values["--mailbox"], let role = options.values["--role"] else {
      throw KitUsage("a file agent needs --mailbox and --role")
    }
    let others = master.agents.values.filter { $0.name != name }.sorted { $0.name < $1.name }
    let users = others.filter { agent in agent.file.map { same($0.mailbox, mailbox) } ?? false }
    if let stranger = users.first(where: { $0.family != family }) {
      throw KitFailure(
        code: "mailbox_of_another_family",
        message: "\(mailbox) is the mailbox of family \(stranger.family)")
    }
    let taken = others.first {
      $0.file?.role == role && ($0.family == family || users.contains($0))
    }
    if let taken {
      throw KitFailure(code: "role_taken", message: "role \(role) is the role of \(taken.name)")
    }
    let shared = users.first?.file
    let arrow = options.values["--arrow"] ?? shared?.arrow ?? "->"
    if let shared, arrow != shared.arrow {
      throw KitFailure(code: "agent_invalid", message: "\(mailbox) uses the arrow \(shared.arrow)")
    }

    let folder = (mailbox as NSString).deletingLastPathComponent
    var notes: [String] = []
    var create: String?
    var info = stat()
    if lstat(mailbox, &info) == 0 {
      guard info.st_mode & S_IFMT == S_IFREG else {
        throw KitFailure(code: "mailbox_unusable", message: "\(mailbox) is not a regular file")
      }
      notes.append("\(mailbox) is already there: not changed")
      if info.st_size > 0 { notes.append("the entries already in it show as unhandled") }
    } else if errno == ENOENT, options.flags.contains("--create-mailbox") {
      create = mailbox
    } else {
      throw KitFailure(
        code: "mailbox_missing",
        message: "\(mailbox) does not exist: create it, or give --create-mailbox")
    }

    let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
    let stateDir = options.values["--state-dir"] ?? "\(home)/.local/state/agent-mail/\(name)"
    let channel: [String: String] = [
      "format": "markdown-headers", "arrow": arrow, "mailbox": mailbox, "role": role,
      "seen": "\(folder)/\(role).seen", "lock": shared?.lock ?? "\(folder)/append.lock",
    ]
    return AddAgentTool.Request(
      mode: .file,
      fields: ["family": family, "mode": "file", "state_dir": stateDir, "file": channel],
      createMailbox: create, notes: notes)
  }

  /// One file under two names is one mailbox.
  private static func same(_ first: String, _ second: String) -> Bool {
    if (first as NSString).standardizingPath == (second as NSString).standardizingPath {
      return true
    }
    var one = stat()
    var two = stat()
    return stat(first, &one) == 0 && stat(second, &two) == 0 && one.st_dev == two.st_dev
      && one.st_ino == two.st_ino
  }
}
