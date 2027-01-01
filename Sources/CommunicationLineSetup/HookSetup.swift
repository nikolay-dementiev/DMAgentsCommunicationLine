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
    /// The entry as it was put in: undo cuts these bytes, whatever a later version would write.
    let entry: Data
  }

  let home: URL
  let files: any FileProbe
  /// Clients whose config folder an environment variable has moved.
  let moved: Set<ClientID>
  /// What a command needs to act on this home; empty for the person's own.
  var atHome = ""

  private static let limit = 1 << 20
  /// Where Claude Code's managed settings lie on a Mac: the file, the folder of further files
  /// and the profile a device manager installs.
  static let managedSettings: [String] = {
    let library = URL(fileURLWithPath: "/Library")
    let folder = library.appendingPathComponent("Application Support")
      .appendingPathComponent("ClaudeCode")
    return [
      folder.appendingPathComponent("managed-settings.json").path,
      folder.appendingPathComponent("managed-settings.d").path,
      library.appendingPathComponent("Managed Preferences")
        .appendingPathComponent("com.anthropic.claudecode.plist").path,
    ]
  }()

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
        wayOut: "`commline setup link --print\(atHome)` shows what to add")
    }
    if moved.contains(agent.client) {
      return Problem(
        code: "hook_folder_moved", why: "an environment variable moves the config folder",
        wayOut: "add the entry there yourself; `--print` shows it")
    }
    let folder = RealFolder.path(agent.folder)
    if folder == "/" || folder == RealFolder.path(home.path) {
      return Problem(
        code: "hook_folder_wide", why: "the folder \(folder) is too wide",
        wayOut: "give the folder of one project")
    }
    let sharing = others.filter {
      $0.name != agent.name && $0.client == agent.client
        && RealFolder.path($0.folder) == folder
    }
    if !sharing.isEmpty {
      return Problem(
        code: "hook_shared_folder",
        why: "\(sharing.map(\.name).joined(separator: ", ")) would share the folder with it",
        wayOut: "give each agent a folder of its own, or ask for one hook")
    }
    if client == .claudeCode, let off = projectSettingsOff(folder) {
      return Problem(
        code: "hooks_off", why: "hooks are turned off in \(off)", wayOut: "turn them on")
    }
    return problem(ofFileFor: client)
  }

  private func projectSettingsOff(_ folder: String) -> String? {
    for name in [".claude/settings.json", ".claude/settings.local.json"] {
      var path = folder + "/" + name
      let kind = files.kind(of: path)
      guard kind != .absent else { continue }
      // The client follows a link, so what lies behind it counts.
      if kind == .link { path = RealFolder.path(path) }
      do {
        let data = try files.contents(of: path, limit: Self.limit)
        if (JSONSpans.value(data) as? [String: Any])?["disableAllHooks"] as? Bool == true {
          return path
        }
      } catch {
        return path
      }
    }
    return nil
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
      Self.managedSettings.contains(where: { files.kind(of: $0) != .absent })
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
    do {
      try LinkTarget(home: home, files: files).clientFile(path)
    } catch let refusal as LinkTarget.Refusal {
      return Problem(code: refusal.code.rawValue, why: refusal.reason, wayOut: refusal.wayOut)
    } catch {
      return Problem(code: "hook_file_unreadable", why: "it cannot be read", wayOut: "correct it")
    }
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
    guard let document = JSONSpans.value(data) as? [String: Any],
      shaped(document, for: entries)
    else {
      return Problem(
        code: "hook_file_unreadable", why: "its hooks are not where this can add one",
        wayOut: "correct it, or ask for no hook")
    }
    if document["disableAllHooks"] as? Bool == true {
      return Problem(
        code: "hooks_off", why: "hooks are turned off in it", wayOut: "turn them on")
    }
    return others(in: document, than: entries)
      ? Problem(
        code: "hook_present", why: "it already names mail-hook in an entry of its own",
        wayOut: "remove that entry")
      : nil
  }

  private func shaped(_ document: [String: Any], for entries: [HookEntries.Entry]) -> Bool {
    guard let value = document["hooks"] else { return true }
    guard let hooks = value as? [String: Any] else { return false }
    return entries.allSatisfy { hooks[$0.event] == nil || hooks[$0.event] is [Any] }
  }

  /// Whether an entry that is not one of ours runs `mail-hook`.
  private func others(
    in document: [String: Any], than entries: [HookEntries.Entry]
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
        in: try JSONSerialization.data(withJSONObject: ["hooks": hooks]))
    } catch {
      return true
    }
  }

  private func codexHooksOff() -> Bool {
    let path = home.appendingPathComponent(".codex/config.toml").path
    guard files.kind(of: path) != .absent else { return false }
    do {
      let text = String(decoding: try files.contents(of: path, limit: Self.limit), as: UTF8.self)
      // `hooks`, `features.hooks` and `features = { hooks = false }`, the names bare or quoted.
      // `codex_hooks` is the older name of the key, still read.
      let name = #"["']?(codex_)?hooks["']?\s*=\s*false\b"#
      let table = #"["']?features["']?"#
      return [
        #"(?m)^\s*"# + name, #"(?m)^\s*"# + table + #"\s*\.\s*"# + name,
        #"(?m)^\s*"# + table + #"\s*=\s*\{[^}\n]*?"# + name,
      ].contains { text.range(of: $0, options: .regularExpression) != nil }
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
      return (
        own, current == own ? [] : entries.map { Added(event: $0.event, made: [], entry: $0.entry) }
      )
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
      added.append(Added(event: entry.event, made: change.made, entry: entry.entry))
    }
    return (data, added)
  }
}
