import CommunicationLineInstall
import Foundation

/// Reads just enough of the mail kit to say who is set up. This module may not depend on the mail
/// targets, so it has its own reader of the master, which accepts version 1 only.
struct MailKitReader {
  private static let masterLimit = 1 << 20
  private static let modes: Set = ["file", "dual", "commline"]

  let home: URL
  /// The folder `AGENT_MAIL_SETTINGS_DIR` names, which the mail programs then use.
  let settingsFolder: String?
  let files: any FileProbe

  private var masterPath: String {
    if let settingsFolder, settingsFolder.hasPrefix("/") {
      return settingsFolder + "/agents_settings.json"
    }
    return home.appendingPathComponent(".config/agent-mail/agents_settings.json").path
  }

  func read(_ notes: inout Notes) -> MailKitFinding {
    let programs = notes.presence(of: MailLayout(home: home).manifestURL.path, using: files)
    var found = notes.presence(of: masterPath, using: files)
    if let settingsFolder, !settingsFolder.isEmpty, !settingsFolder.hasPrefix("/") {
      notes.add("AGENT_MAIL_SETTINGS_DIR", "is not an absolute path, so the master is not known")
      found = nil
    }
    let (master, agents) = master(found, notes: &notes)
    let state: MailKitFinding.State
    if programs == true || found == true {
      state = .present
    } else {
      state = programs == nil || found == nil ? .unknown : .absent
    }
    return MailKitFinding(state: state, master: master, agents: agents, masterPath: masterPath)
  }

  private func master(
    _ found: Bool?, notes: inout Notes
  ) -> (MailKitFinding.Master, [MailAgentFinding]) {
    guard let found else { return (.unknown, []) }
    guard found else { return (.absent, []) }
    let data: Data
    do {
      data = try files.contents(of: masterPath, limit: Self.masterLimit)
    } catch {
      notes.add(masterPath, "\(error)")
      return (.unknown, [])
    }
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let version = root["version"] as? Int
    else {
      notes.add(masterPath, "is not a JSON object with a version")
      return (.invalid, [])
    }
    guard version == 1 else {
      notes.add(masterPath, "has version \(version), which this program does not know")
      return (.unknownVersion, [])
    }
    guard let agents = Self.agents(in: root) else {
      notes.add(masterPath, "lists its agents in a shape this program does not know")
      return (.invalid, [])
    }
    return (.readable, agents)
  }

  /// Nil when any agent is not understood: half a list would read as the whole one.
  private static func agents(in root: [String: Any]) -> [MailAgentFinding]? {
    guard let objects = root["agents"] as? [String: Any] else { return nil }
    var agents: [MailAgentFinding] = []
    for name in objects.keys.sorted() {
      guard let object = objects[name] as? [String: Any],
        let family = object["family"] as? String,
        let mode = object["mode"] as? String, modes.contains(mode)
      else { return nil }
      var mailbox: String?
      if let file = object["file"], !(file is NSNull) {
        guard let path = (file as? [String: Any])?["mailbox"] as? String, path.hasPrefix("/") else {
          return nil
        }
        mailbox = path
      }
      agents.append(
        MailAgentFinding(
          name: name, family: family, mode: mode, mailbox: mailbox,
          role: (object["file"] as? [String: Any])?["role"] as? String,
          stateFolder: object["state_dir"] as? String))
    }
    return agents
  }
}
