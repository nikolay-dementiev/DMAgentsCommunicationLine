import AgentMailWakeState
import Foundation

/// The clients `mail-hook` speaks to.
public enum ClientKind: String, Sendable, CaseIterable, Codable {
  case claudeCode = "claude-code"
  case codex
  case qwenCode = "qwen-code"
  case copilotCli = "copilot-cli"
}

/// One line of `wake.json`: which agent a session of a client in a folder is.
public struct WakeBinding: Sendable, Equatable {
  public enum Agent: Sendable, Equatable {
    case facade(name: String, settingsDir: String?, stateDir: String?)
    case commline(name: String, binary: String, store: String, tokenFile: String, stateDir: String)

    public var name: String {
      switch self {
      case .facade(let name, _, _), .commline(let name, _, _, _, _): return name
      }
    }
  }

  public let client: ClientKind
  public let folder: String
  public let agent: Agent
  /// The program the wake text names for a commline agent, when its client has to use another
  /// one than `binary`: the one a sandbox rule of that client allows.
  public let agentEntry: String?

  public init(client: ClientKind, folder: String, agent: Agent, agentEntry: String? = nil) {
    self.client = client
    self.folder = folder
    self.agent = agent
    self.agentEntry = agentEntry
  }
}

/// `wake.json` version 1. One broken entry refuses the whole file.
public struct WakeConfig: Sendable, Equatable {
  public struct Fault: Error, CustomStringConvertible {
    public let description: String
  }

  public var agents: [WakeBinding]
  /// What `mail-wake` owns. A field it cannot read is not a reason to refuse the file: the hook
  /// must keep finding its binding. The one who writes sees `notificationsFault`.
  public var notifications = NotificationSettings()
  public private(set) var notificationsFault: String?
  /// The unreadable field as it was, so that a rewrite does not erase it.
  private var unreadableNotifications: Data?
  /// Top-level keys this version does not know, as JSON fragments, written back unchanged.
  private var extras: [String: Data] = [:]

  public init(agents: [WakeBinding] = []) {
    self.agents = agents
  }

  /// Nil when the field is readable, else why not.
  public func requireReadableNotifications() throws {
    if let notificationsFault { throw Fault(description: "notifications: \(notificationsFault)") }
  }

  public static func parse(_ data: Data) throws -> WakeConfig {
    let document = try JSONDecoder().decode(Document.self, from: data)
    guard document.version == 1 else {
      throw Fault(description: "wake.json version \(document.version) is not known")
    }
    var config = WakeConfig(agents: try document.agents.map { try $0.binding() })
    try config.validate()
    config.readTheRest(of: data)
    return config
  }

  private mutating func readTheRest(of data: Data) {
    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      return
    }
    for (key, value) in object where !["version", "agents", "notifications"].contains(key) {
      if let fragment = try? JSONSerialization.data(
        withJSONObject: value, options: .fragmentsAllowed)
      {
        extras[key] = fragment
      }
    }
    guard let raw = object["notifications"] else { return }
    do {
      notifications = try NotificationSettings.parse(raw)
    } catch {
      notificationsFault = "\(error)"
      unreadableNotifications = try? JSONSerialization.data(
        withJSONObject: raw, options: .fragmentsAllowed)
    }
  }

  public func encoded() throws -> Data {
    try validate()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let base = try encoder.encode(Document(version: 1, agents: agents.map(Entry.init)))
    guard var object = try JSONSerialization.jsonObject(with: base) as? [String: Any] else {
      throw Fault(description: "the document is not an object")
    }
    for (key, fragment) in extras {
      object[key] = try JSONSerialization.jsonObject(with: fragment, options: .fragmentsAllowed)
    }
    if let unreadableNotifications {
      object["notifications"] = try JSONSerialization.jsonObject(
        with: unreadableNotifications, options: .fragmentsAllowed)
    } else if notifications != NotificationSettings() {
      object["notifications"] = notifications.jsonObject()
    }
    return try JSONSerialization.data(
      withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
  }

  /// The entry of that client whose folder is this directory itself: not one below or above it.
  public func binding(client: ClientKind, directory: String) -> WakeBinding? {
    guard let wanted = Self.identity(directory) else { return nil }
    return agents.first {
      // A bound folder that was replaced by a link would hand its mail to what it points at.
      guard $0.client == client, let found = Self.identity($0.folder, follow: false) else {
        return false
      }
      return found == wanted
    }
  }

  /// The entry whose folder `directory` is strictly below. It never stands for that folder; it
  /// is what the log names when a session has moved down into it.
  public func binding(client: ClientKind, above directory: String) -> WakeBinding? {
    var folder = (directory as NSString).standardizingPath
    while folder != "/" && !folder.isEmpty {
      folder = (folder as NSString).deletingLastPathComponent
      if let found = binding(client: client, directory: folder) { return found }
    }
    return nil
  }

  private func validate() throws {
    var seen: Set<String> = []
    for binding in agents {
      try Self.check(name: binding.agent.name)
      let paths = [binding.folder] + Self.paths(of: binding.agent)
      for path in paths { try Self.check(path: path) }
      if let entry = binding.agentEntry { try Self.check(entry: entry) }
      guard seen.insert("\(binding.client.rawValue)\n\(binding.folder)").inserted else {
        throw Fault(
          description: "two entries for \(binding.client.rawValue) in \(binding.folder)")
      }
    }
  }

  private static func paths(of agent: WakeBinding.Agent) -> [String] {
    switch agent {
    case .facade(_, let settingsDir, let stateDir):
      return [settingsDir, stateDir].compactMap { $0 }
    case .commline(_, let binary, let store, let tokenFile, let stateDir):
      return [binary, store, tokenFile, stateDir]
    }
  }

  /// Absolute, and without a control character: a path is printed into the wake text.
  public static func check(path: String) throws {
    guard path.hasPrefix("/"), !hasHiddenCharacter(path), !hasBacktick(path) else {
      throw Fault(description: "not an absolute plain path: \(path.debugDescription)")
    }
  }

  /// A program a sandbox rule is to match: its word is written without quotes, so it has to be
  /// one that no shell reads as anything else.
  public static func check(entry: String) throws {
    try check(path: entry)
    let plain = CharacterSet(
      charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./=:@,-")
    guard entry.unicodeScalars.allSatisfy(plain.contains) else {
      throw Fault(description: "not a program name without quotes: \(entry.debugDescription)")
    }
  }

  /// What the facade accepts as a name, and no leading hyphen that a program would read as a flag.
  public static func check(name: String) throws {
    guard !name.isEmpty, name.count <= 64, !name.hasPrefix("."), !name.hasPrefix("-"),
      !name.contains("/"), !hasHiddenCharacter(name), !hasBacktick(name)
    else { throw Fault(description: "not an agent name: \(name.debugDescription)") }
  }

  /// The command in the wake text stands between backticks.
  private static func hasBacktick(_ text: String) -> Bool { text.unicodeScalars.contains("`") }

  /// Control, format and line separator characters change what a shown line looks like.
  private static func hasHiddenCharacter(_ text: String) -> Bool {
    let hidden: Set<Unicode.GeneralCategory> = [
      .control, .format, .lineSeparator, .paragraphSeparator,
    ]
    return text.unicodeScalars.contains { hidden.contains($0.properties.generalCategory) }
  }

  static func identity(_ directory: String, follow: Bool = true) -> [UInt64]? {
    var info = stat()
    guard (follow ? stat(directory, &info) : lstat(directory, &info)) == 0,
      info.st_mode & S_IFMT == S_IFDIR
    else { return nil }
    return [UInt64(info.st_dev), info.st_ino]
  }
}

// MARK: - The document

extension WakeConfig {
  private struct Document: Codable {
    let version: Int
    let agents: [Entry]
  }

  private struct Entry: Codable {
    struct Facade: Codable {
      let name: String
      let settingsDir: String?
      let stateDir: String?

      enum CodingKeys: String, CodingKey {
        case name
        case settingsDir = "settings_dir"
        case stateDir = "state_dir"
      }
    }

    struct Commline: Codable {
      let name: String
      let binary: String
      let store: String
      let tokenFile: String
      let stateDir: String
      let agentEntry: String?

      enum CodingKeys: String, CodingKey {
        case name, binary, store
        case agentEntry = "agent_entry"
        case tokenFile = "token_file"
        case stateDir = "state_dir"
      }
    }

    let client: ClientKind
    let folder: String
    let facade: Facade?
    let commline: Commline?

    init(_ binding: WakeBinding) {
      client = binding.client
      folder = binding.folder
      switch binding.agent {
      case .facade(let name, let settingsDir, let stateDir):
        facade = Facade(name: name, settingsDir: settingsDir, stateDir: stateDir)
        commline = nil
      case .commline(let name, let binary, let store, let tokenFile, let stateDir):
        facade = nil
        commline = Commline(
          name: name, binary: binary, store: store, tokenFile: tokenFile, stateDir: stateDir,
          agentEntry: binding.agentEntry)
      }
    }

    func binding() throws -> WakeBinding {
      let agent: WakeBinding.Agent
      switch (facade, commline) {
      case (let value?, nil):
        agent = .facade(
          name: value.name, settingsDir: value.settingsDir, stateDir: value.stateDir)
      case (nil, let value?):
        agent = .commline(
          name: value.name, binary: value.binary, store: value.store, tokenFile: value.tokenFile,
          stateDir: value.stateDir)
      default:
        throw Fault(description: "an entry for \(folder) needs exactly one of facade and commline")
      }
      return WakeBinding(
        client: client, folder: folder, agent: agent, agentEntry: commline?.agentEntry)
    }
  }
}
