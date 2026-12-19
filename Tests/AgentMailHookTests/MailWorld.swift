import AgentMailAdapters
import AgentMailHook
import AgentMailTestSupport
import Foundation

/// A file-mailbox agent `alice` (role ALPHA) with its settings script under a temporary home.
struct MailWorld {
  let folder = TemporaryFolder()

  var home: String { folder.file("home") }
  var stateDir: String { folder.file("state") }
  var settingsDir: String { "\(home)/.config/agent-mail" }
  var mailbox: String { folder.file("box/MAILBOX.md") }
  var project: String { folder.file("project") }

  var binding: WakeBinding {
    WakeBinding(
      client: .claudeCode, folder: project,
      agent: .facade(name: "alice", settingsDir: nil, stateDir: nil))
  }

  init() throws {
    for name in [settingsDir, project, folder.file("box")] {
      try FileManager.default.createDirectory(
        atPath: name, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    folder.write("box/MAILBOX.md", "")
    let document: [String: Any] = [
      "version": 1, "agent": "alice", "family": "fam", "mode": "file", "state_dir": stateDir,
      "file": [
        "format": "markdown-headers", "arrow": "->", "mailbox": mailbox, "role": "ALPHA",
        "seen": folder.file("box/ALPHA.seen"), "lock": folder.file("box/append.lock"),
      ],
      "peers": [["name": "bob", "role": "BETA"]],
    ]
    try JSONSerialization.data(withJSONObject: document).write(
      to: URL(fileURLWithPath: folder.file("alice.json")))
    try script("cat '\(folder.file("alice.json"))'")
  }

  /// Gives `alice` a commline channel on `service`, beside the file mailbox.
  func addCommline(_ service: CommlineTestService, as agent: CommlineTestService.Agent) throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: folder.file("alice.json")))
    var document = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    document["mode"] = "dual"
    document["commline"] = [
      "binary": service.commlineBinary, "store": service.store, "principal_id": agent.principalID,
      "token_file": agent.tokenFile,
    ]
    try JSONSerialization.data(withJSONObject: document).write(
      to: URL(fileURLWithPath: folder.file("alice.json")))
  }

  func script(_ body: String) throws {
    let path = "\(settingsDir)/agents_settings_alice.sh"
    try "#!/bin/bash\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
  }

  func deliver(_ subject: String, body: String = "the body") throws {
    let entry = "\n## 2026-10-17 09:05 [BETA -> ALPHA: TASK] \(subject)\n\n\(body)\n"
    let text = try String(contentsOfFile: mailbox, encoding: .utf8) + entry
    try text.write(toFile: mailbox, atomically: true, encoding: .utf8)
  }

  func counter() -> MailCounter {
    MailCounter(
      home: home, runner: ProcessGroupRunner(groups: ProcessGroups()),
      scriptTimeout: .seconds(hangGuard),
      channelTimeout: .seconds(hangGuard)
    ) { _ in }
  }
}
