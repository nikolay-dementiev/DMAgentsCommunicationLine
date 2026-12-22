import CommunicationLineInstall
import Foundation

/// Which client file gets the hook of an agent, what stands in the way, and what the file holds
/// with the hook in it.
struct HookSetup {
  struct Problem: Equatable {
    let code: String
    let why: String
    let wayOut: String
  }

  /// What one addition put into a file, so that exactly that can be taken out.
  struct Added: Equatable {
    let event: String
    let made: [HookFile.Container]
  }

  let home: URL
  let files: any FileProbe
  /// Clients whose config folder an environment variable has moved.
  let moved: Set<ClientID>

  private static let limit = 1 << 20
  private static let managedSettings = URL(fileURLWithPath: "/Library")
    .appendingPathComponent("Application Support")
    .appendingPathComponent("ClaudeCode")
    .appendingPathComponent("managed-settings.json").path

  static func client(_ id: ClientID) -> HookClient? { HookClient(rawValue: id.rawValue) }

  func path(of client: HookClient) -> String {
    let relative =
      switch client {
      case .claudeCode: ".claude/settings.json"
      case .codex: ".codex/hooks.json"
      case .copilot: ".copilot/hooks/agent-mail.json"
      }
    return home.appendingPathComponent(relative).path
  }

  /// `others` are all agents that ask for a hook, this one among them.
  func problem(of agent: SetupAnswers.Agent, among others: [SetupAnswers.Agent]) -> Problem? {
    guard let client = Self.client(agent.client) else {
      return Problem(
        code: "hook_unsupported_client", why: "setup writes no hook for this client",
        wayOut: "`commline setup link --print` shows what to add")
    }
    if moved.contains(agent.client) {
      return Problem(
        code: "hook_folder_moved", why: "an environment variable moves the config folder",
        wayOut: "add the entry there yourself; `--print` shows it")
    }
    let folder = URL(fileURLWithPath: agent.folder).standardizedFileURL.path
    if folder == "/" || folder == home.standardizedFileURL.path {
      return Problem(
        code: "hook_folder_wide", why: "the folder \(folder) is too wide",
        wayOut: "give the folder of one project")
    }
    let sharing = others.filter {
      $0.name != agent.name && $0.client == agent.client
        && URL(fileURLWithPath: $0.folder).standardizedFileURL.path == folder
    }
    if !sharing.isEmpty {
      return Problem(
        code: "hook_shared_folder",
        why: "\(sharing.map(\.name).joined(separator: ", ")) would share the folder with it",
        wayOut: "give each agent a folder of its own, or ask for one hook")
    }
    return problem(ofFileFor: client)
  }

  /// The entries the client's file needs, or why it cannot take them.
  private func problem(ofFileFor client: HookClient) -> Problem? {
    let entries: [HookEntries.Entry]
    do {
      entries = try HookEntries.of(client, home: home.path)
    } catch {
      return Problem(
        code: "hook_home_not_quotable", why: "the home cannot be put into a command line",
        wayOut: "`--print` shows the entry")
    }
    if client == .claudeCode,
      files.kind(of: Self.managedSettings) != .absent
    {
      return Problem(
        code: "hook_managed", why: "managed settings are in force on this Mac",
        wayOut: "ask who manages them")
    }
    if client == .codex, codexHooksOff() {
      return Problem(
        code: "hooks_off", why: "hooks are turned off in config.toml",
        wayOut: "turn them on, or ask for no hook")
    }
    let path = path(of: client)
    guard files.kind(of: path) != .absent else { return nil }
    let data: Data
    do {
      data = try files.contents(of: path, limit: Self.limit)
    } catch {
      return Problem(code: "hook_file_unreadable", why: "it cannot be read", wayOut: "correct it")
    }
    if client == .copilot {
      return data == Self.own(entries)
        ? nil
        : Problem(
          code: "hook_present", why: "the file is there and is not the one setup writes",
          wayOut: "move it aside")
    }
    do {
      _ = try JSONSpans(data)
    } catch {
      return Problem(
        code: "hook_file_unreadable", why: "it is not plain JSON this can add to",
        wayOut: "correct it, or ask for no hook")
    }
    let document = JSONSpans.value(data) as? [String: Any] ?? [:]
    if document["disableAllHooks"] as? Bool == true {
      return Problem(
        code: "hooks_off", why: "hooks are turned off in it", wayOut: "turn them on")
    }
    return others(in: document, than: entries, by: client)
      ? Problem(
        code: "hook_present", why: "it already names mail-hook in an entry of its own",
        wayOut: "remove that entry")
      : nil
  }

  /// Whether an entry that is not one of ours runs `mail-hook`.
  private func others(
    in document: [String: Any], than entries: [HookEntries.Entry], by client: HookClient
  ) -> Bool {
    var hooks = document["hooks"] as? [String: Any] ?? [:]
    for entry in entries {
      let wanted = JSONSpans.value(entry.entry) as? NSObject
      if let list = hooks[entry.event] as? [Any] {
        hooks[entry.event] = list.filter { ($0 as? NSObject) != wanted }
      }
    }
    do {
      return HookEntries.named(
        in: try JSONSerialization.data(withJSONObject: ["hooks": hooks]), by: client)
    } catch {
      return true
    }
  }

  private func codexHooksOff() -> Bool {
    let path = home.appendingPathComponent(".codex/config.toml").path
    guard files.kind(of: path) != .absent else { return false }
    do {
      let text = String(decoding: try files.contents(of: path, limit: Self.limit), as: UTF8.self)
      return text.range(of: #"(?m)^\s*hooks\s*=\s*false\b"#, options: .regularExpression) != nil
    } catch {
      return true
    }
  }

  // MARK: - The file with the hook

  /// Copilot's file is ours alone.
  static func own(_ entries: [HookEntries.Entry]) -> Data {
    let list = entries.map { "\"\($0.event)\":[\(String(decoding: $0.entry, as: UTF8.self))]" }
    return Data("{\"version\":1,\"hooks\":{\(list.joined(separator: ","))}}\n".utf8)
  }

  /// The bytes the file has to hold, and what that adds. An entry that is there already, the
  /// same, is found and not added. Nothing added means the file is as it is.
  func change(for client: HookClient, current: Data?) throws -> (data: Data, added: [Added]) {
    let entries = try HookEntries.of(client, home: home.path)
    if client == .copilot {
      let own = Self.own(entries)
      return (own, current == own ? [] : entries.map { Added(event: $0.event, made: []) })
    }
    var data = current ?? Data("{}\n".utf8)
    var added: [Added] = []
    for entry in entries {
      let document = JSONSpans.value(data) as? [String: Any]
      let list = (document?["hooks"] as? [String: Any])?[entry.event] as? [Any] ?? []
      let wanted = JSONSpans.value(entry.entry) as? NSObject
      if list.contains(where: { ($0 as? NSObject) == wanted }) { continue }
      let change = try HookFile.adding(entry.entry, to: data, event: entry.event)
      data = change.data
      added.append(Added(event: entry.event, made: change.made))
    }
    return (data, added)
  }
}
