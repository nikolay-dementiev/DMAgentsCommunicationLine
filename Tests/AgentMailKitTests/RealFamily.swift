import AgentMailCommlineChannel
import AgentMailFileChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

/// The kit tools give a channel five seconds by default. A test of what they report must not
/// depend on a program answering that fast.
let patientChannels = ["--channel-timeout", String(Int(hangGuard))]

/// Two agents of family `fam` on a real commline service and one shared mailbox file.
final class RealFamily: @unchecked Sendable {
  let folder = TemporaryFolder()
  let service: CommlineTestService
  let alice: CommlineTestService.Agent
  let bob: CommlineTestService.Agent
  var master: MasterFile
  var rawMaster: Data

  static let id1 = "11111111-1111-4111-8111-111111111111"
  static let id2 = "22222222-2222-4222-8222-222222222222"

  init() async throws {
    let started = try await CommlineTestService.start()
    let first = try await started.addAgent(family: "fam", name: "alice")
    let second = try await started.addAgent(family: "fam", name: "bob")
    let observer = try await started.issueObserverToken()
    service = started
    alice = first
    bob = second
    let root = folder.path
    func file(_ role: String) -> [String: Any] {
      [
        "format": "markdown-headers", "arrow": "->", "mailbox": "\(root)/box/MAILBOX.md",
        "role": role, "seen": "\(root)/box/\(role).seen", "lock": "\(root)/box/append.lock",
      ]
    }
    func channel(_ agent: CommlineTestService.Agent) -> [String: Any] {
      [
        "binary": started.commlineBinary, "store": started.store,
        "principal_id": agent.principalID, "token_file": agent.tokenFile,
      ]
    }
    let object: [String: Any] = [
      "version": 1, "families": ["fam": ["observer_token_file": observer]],
      "agents": [
        "alice": [
          "family": "fam", "mode": "dual", "state_dir": "\(root)/state/alice",
          "file": file("ALPHA"), "commline": channel(first),
        ],
        "bob": [
          "family": "fam", "mode": "dual", "state_dir": "\(root)/state/bob",
          "file": file("BETA"), "commline": channel(second),
        ],
      ],
    ]
    rawMaster = try JSONSerialization.data(withJSONObject: object)
    master = try MasterFile.parse(rawMaster)
    folder.write("box/MAILBOX.md", "")  // creating a mailbox is a setup step, not the facade's
  }

  private func peerBob() -> Peer {
    Peer(name: "bob", role: "BETA", principalID: bob.principalID, mode: .dual)
  }

  /// Sends from alice to bob on the named channels, the way the facade's channels do.
  func send(_ id: String, route: Mode = .dual, file: Bool = true, commline: Bool = true)
    async throws
  {
    let mail = OutgoingMail(
      mailID: id, tag: "INFO", subject: "Hello \(id.prefix(2))", body: "B", route: route)
    let aliceSettings = master.agents["alice"]
    if file, let channel = aliceSettings?.file {
      _ = try await FileMailboxChannel(
        config: channel, peers: [peerBob()], timeZone: .gmt, now: { Date() }
      ).deliver(mail, to: peerBob())
    }
    if commline, let channel = aliceSettings?.commline {
      _ = try await CommlineChannel(
        config: channel, peers: [peerBob()], runner: FoundationProcessRunner(),
        timeout: .seconds(hangGuard)
      ).deliver(mail, to: peerBob())
    }
  }

  /// Sends from bob to alice on commline only.
  func sendBack(_ id: String) async throws {
    let peer = Peer(name: "alice", role: "ALPHA", principalID: alice.principalID, mode: .dual)
    let mail = OutgoingMail(mailID: id, tag: "INFO", subject: "Back", body: "B", route: .dual)
    guard let channel = master.agents["bob"]?.commline else { return }
    _ = try await CommlineChannel(
      config: channel, peers: [peer], runner: FoundationProcessRunner(),
      timeout: .seconds(hangGuard)
    ).deliver(mail, to: peer)
  }

  /// Sets the mode of every agent in the master.
  func setModes(_ mode: String) {
    guard
      var object = (try? JSONSerialization.jsonObject(with: rawMaster)) as? [String: Any],
      var agents = object["agents"] as? [String: Any]
    else { return }
    for (name, value) in agents {
      guard var entry = value as? [String: Any] else { continue }
      entry["mode"] = mode
      agents[name] = entry
    }
    object["agents"] = agents
    rawMaster = (try? JSONSerialization.data(withJSONObject: object)) ?? rawMaster
    if let parsed = try? MasterFile.parse(rawMaster) { master = parsed }
  }

  /// Gives every agent the marker of a verified facade, which a flip away from `file` asks for.
  func markFacades() {
    guard
      var object = (try? JSONSerialization.jsonObject(with: rawMaster)) as? [String: Any],
      var agents = object["agents"] as? [String: Any]
    else { return }
    for (name, value) in agents {
      guard var entry = value as? [String: Any] else { continue }
      entry["facade"] = ["reference_ms": 1000, "verified_ms": 2000]
      agents[name] = entry
    }
    object["agents"] = agents
    rawMaster = (try? JSONSerialization.data(withJSONObject: object)) ?? rawMaster
    if let parsed = try? MasterFile.parse(rawMaster) { master = parsed }
  }

  /// Writes the view scripts next to the master, as `mail-settings generate` does.
  func writeScripts() throws {
    let directory = try writeSettings()
    for name in master.agents.keys {
      let path = "\(directory)/agents_settings_\(name).sh"
      try ViewScript.text(agent: name).write(toFile: path, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }
  }

  /// Writes the master into a settings folder and returns the folder.
  func writeSettings() throws -> String {
    let directory = folder.file("settings")
    try FileManager.default.createDirectory(
      atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try rawMaster.write(to: URL(fileURLWithPath: "\(directory)/agents_settings.json"))
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: "\(directory)/agents_settings.json")
    return directory
  }

  /// Makes every agent a file-only one.
  func removeCommline() {
    guard
      var object = (try? JSONSerialization.jsonObject(with: rawMaster)) as? [String: Any],
      var agents = object["agents"] as? [String: Any]
    else { return }
    for (name, value) in agents {
      guard var entry = value as? [String: Any] else { continue }
      entry["commline"] = NSNull()
      agents[name] = entry
    }
    object["agents"] = agents
    rawMaster = (try? JSONSerialization.data(withJSONObject: object)) ?? rawMaster
    if let parsed = try? MasterFile.parse(rawMaster) { master = parsed }
  }

  /// Points every agent's commline channel at another program.
  func useCommlineBinary(_ path: String) {
    guard
      var object = (try? JSONSerialization.jsonObject(with: rawMaster)) as? [String: Any],
      var agents = object["agents"] as? [String: Any]
    else { return }
    for (name, value) in agents {
      guard var entry = value as? [String: Any], var channel = entry["commline"] as? [String: Any]
      else { continue }
      channel["binary"] = path
      entry["commline"] = channel
      agents[name] = entry
    }
    object["agents"] = agents
    rawMaster = (try? JSONSerialization.data(withJSONObject: object)) ?? rawMaster
    if let parsed = try? MasterFile.parse(rawMaster) { master = parsed }
  }

  func plantEvent(agent: String, atMs: Int, kind: String, detail: String) {
    let line: [String: Any] = [
      "v": 1, "at_ms": atMs, "op": "wait", "kind": kind, "channel": NSNull(), "detail": detail,
      "mail_id": NSNull(),
    ]
    let data = (try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])) ?? Data()
    let directory = "\(folder.path)/state/\(agent)"
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    let path = "\(directory)/events.jsonl"
    let existing = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    try? (existing + String(decoding: data, as: UTF8.self) + "\n").write(
      toFile: path, atomically: true, encoding: .utf8)
  }

  func reconcile() async -> ReconciliationReport {
    await Reconciler(runner: FoundationProcessRunner(), timeout: .seconds(hangGuard))
      .reconcile(master: master, family: "fam")
  }
}
