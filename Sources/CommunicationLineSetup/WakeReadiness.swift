import CommunicationLineInstall
import Foundation

/// Whether an agent can be woken: what is looked at before a person is asked to switch it on.
public struct WakeReadiness {
  public struct Refusal: Error, Equatable {
    public let code: String
    public let why: String
    public let wayOut: String
  }

  private let home: URL
  private let files: any FileProbe
  private let store: String
  private let managedSettings: [String]
  private static let limit = 1 << 20

  public init(
    home: URL, files: any FileProbe, store: String, managedSettings: [String]? = nil
  ) {
    self.home = home
    self.files = files
    self.store = store
    self.managedSettings = managedSettings ?? HookSetup.managedSettings
  }

  /// The folders the agent is bound to, each with a hook that reports every event.
  /// - Parameter identify: the principal id a token file stands for.
  public func check(
    agentID: String, name: String, identify: (String) throws -> String
  ) throws -> [String] {
    try requireProgram()
    let folders = try boundFolders(agentID: agentID, name: name, identify: identify)
    for folder in folders { try requireSettings(for: folder) }
    return folders
  }

  private func requireProgram() throws {
    guard files.kind(of: HostLayout(home: home).starterBinary.path) == .file else {
      throw Refusal(
        code: "program_missing", why: "the program that wakes sessions is not installed",
        wayOut: "run `commline install` again")
    }
  }

  private func boundFolders(
    agentID: String, name: String, identify: (String) throws -> String
  ) throws -> [String] {
    let lines = try WakeBindings.read(home: home, files: files).lines
    let wanted = RealFolder.path(store)
    // A binding whose token no longer works is another agent's concern, unless none is ours.
    var unidentified: [String] = []
    let own = lines.filter { line in
      guard let token = line.fields["token_file"], let other = line.fields["store"],
        RealFolder.path(other) == wanted
      else { return false }
      do {
        return try identify(token) == agentID
      } catch {
        unidentified.append("\(line.name): \(error)")
        return false
      }
    }
    guard !own.isEmpty else {
      throw Refusal(
        code: "no_mailbox",
        why: "no hook binding gives this agent a commline mailbox"
          + (unidentified.isEmpty
            ? "" : "; not readable: " + unidentified.joined(separator: ", ")),
        wayOut: "bind it with `mail-hook bind`, as the hooks page shows")
    }
    // A line without a token file is a file mailbox.
    guard !lines.contains(where: { $0.name == name && $0.fields["token_file"] == nil }) else {
      throw Refusal(
        code: "file_mailbox",
        why: "the agent also has a file mailbox, which nothing would wake for",
        wayOut: "move it to commline alone first")
    }
    let folders = own.filter { $0.client == HookClient.claudeCode.rawValue }.map(\.folder)
    guard !folders.isEmpty else {
      throw Refusal(
        code: "not_claude_code", why: "only a Claude Code session can be woken",
        wayOut: "switch on an agent that runs in Claude Code")
    }
    return folders
  }

  private func requireSettings(for folder: String) throws {
    let own = [
      home.appendingPathComponent(".claude/settings.json").path,
      folder + "/.claude/settings.json", folder + "/.claude/settings.local.json",
    ]
    var commands: [String: [[String: Any]]] = [:]
    for path in own + managedSettings {
      let document = try settings(at: path)
      if document["disableAllHooks"] as? Bool == true
        || document["allowManagedHooksOnly"] as? Bool == true
      {
        throw Refusal(
          code: "hooks_off", why: "hooks are turned off in \(path)", wayOut: "turn them on")
      }
      if let inbound = document["crossSessionInbound"] as? String,
        ["hold", "refuse"].contains(inbound)
      {
        throw Refusal(
          code: "inbound_refused",
          why: "\(path) says crossSessionInbound \(inbound): the line would not be taken",
          wayOut: "remove that setting, or do not switch waking on")
      }
      for (event, groups) in document["hooks"] as? [String: Any] ?? [:] {
        for group in groups as? [[String: Any]] ?? [] {
          commands[event, default: []] += group["hooks"] as? [[String: Any]] ?? []
        }
      }
    }
    for entry in try HookEntries.of(.claudeCode, home: home.path) {
      let wanted = Self.commands(of: entry.entry)
      let present = commands[entry.event, default: []]
      guard wanted.allSatisfy({ one in present.contains { Self.same($0, one) } }) else {
        throw Refusal(
          code: "hook_missing",
          why: "the hook of \(folder) does not report the event \(entry.event)",
          wayOut: "add the entries the hooks page gives")
      }
    }
  }

  private static func commands(of entry: Data) -> [[String: Any]] {
    (JSONSpans.value(entry) as? [String: Any])?["hooks"] as? [[String: Any]] ?? []
  }

  /// The same program told the same thing; a timeout may differ.
  private static func same(_ one: [String: Any], _ other: [String: Any]) -> Bool {
    one["command"] as? String == other["command"] as? String
      && one["args"] as? [String] == other["args"] as? [String]
  }

  /// What a settings file says; nothing when there is none.
  private func settings(at path: String) throws -> [String: Any] {
    var target = path
    switch files.kind(of: target) {
    case .absent: return [:]
    // The client follows a link, so what lies behind it counts.
    case .link: target = RealFolder.path(target)
    default: break
    }
    let unreadable = Refusal(
      code: "settings_unreadable", why: "\(path) cannot be read", wayOut: "correct it")
    do {
      let data = try files.contents(of: target, limit: Self.limit)
      guard let document = JSONSpans.value(data) as? [String: Any] else { throw unreadable }
      return document
    } catch is ProbeFailure {
      throw unreadable
    }
  }
}
