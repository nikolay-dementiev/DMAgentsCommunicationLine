import Foundation

/// The configuration an agent's settings view script prints (JSON version 1).
public struct AgentSettings: Sendable, Equatable {
  public struct FileChannel: Sendable, Equatable {
    public let format: String
    public let arrow: String
    public let mailbox: String
    public let role: String
    public let seen: String
    public let lock: String

    public init(
      format: String, arrow: String, mailbox: String, role: String, seen: String, lock: String
    ) {
      self.format = format
      self.arrow = arrow
      self.mailbox = mailbox
      self.role = role
      self.seen = seen
      self.lock = lock
    }
  }

  public struct CommlineChannel: Sendable, Equatable {
    public let binary: String
    public let store: String
    public let principalID: String
    public let tokenFile: String

    public init(binary: String, store: String, principalID: String, tokenFile: String) {
      self.binary = binary
      self.store = store
      self.principalID = principalID
      self.tokenFile = tokenFile
    }
  }

  public let agent: String
  public let family: String
  public let mode: Mode
  public let stateDir: String
  public let file: FileChannel?
  public let commline: CommlineChannel?
  public let peers: [Peer]

  public init(
    agent: String, family: String, mode: Mode, stateDir: String, file: FileChannel?,
    commline: CommlineChannel?, peers: [Peer]
  ) {
    self.agent = agent
    self.family = family
    self.mode = mode
    self.stateDir = stateDir
    self.file = file
    self.commline = commline
    self.peers = peers
  }

  /// A peer of a family other than the agent's own. A peer without a family is of the own one.
  public func isForeign(_ peer: Peer) -> Bool {
    peer.family != nil && peer.family != family
  }

  public var configuredChannels: Set<ChannelID> {
    var set = Set<ChannelID>()
    if file != nil { set.insert(.file) }
    if commline != nil { set.insert(.commline) }
    return set
  }

  /// Parses and validates a document. Any fault rejects the whole document.
  public static func parse(_ data: Data) throws -> AgentSettings {
    guard let object = try? JSONSerialization.jsonObject(with: data),
      let root = object as? [String: Any]
    else { throw SettingsError.invalid("the document is not a JSON object") }
    guard let version = root["version"] as? Int, version == 1 else {
      throw SettingsError.invalid("version must be 1")
    }
    guard let modeText = root["mode"] as? String, let mode = Mode(parsing: modeText) else {
      throw SettingsError.invalid("mode must be file, dual or commline")
    }
    return AgentSettings(
      agent: try text(root, "agent"),
      family: try text(root, "family"),
      mode: mode,
      stateDir: try path(root, "state_dir"),
      file: try fileChannel(root["file"]),
      commline: try commlineChannel(root["commline"]),
      peers: try peers(root["peers"], ownFamily: try text(root, "family")))
  }

  private static func text(_ dict: [String: Any], _ key: String) throws -> String {
    guard let value = dict[key] as? String, !value.isEmpty, !value.contains(where: \.isNewline)
    else { throw SettingsError.invalid("\(key) must be a non-empty string") }
    return value
  }

  private static func path(_ dict: [String: Any], _ key: String) throws -> String {
    let value = try text(dict, key)
    guard value.hasPrefix("/") else {
      throw SettingsError.invalid("\(key) must be an absolute path")
    }
    return value
  }

  private static func block(_ value: Any?, _ name: String) throws -> [String: Any]? {
    if value == nil || value is NSNull { return nil }
    guard let dict = value as? [String: Any] else {
      throw SettingsError.invalid("\(name) must be an object or null")
    }
    return dict
  }

  private static func fileChannel(_ value: Any?) throws -> FileChannel? {
    guard let dict = try block(value, "file") else { return nil }
    let format = try text(dict, "format")
    guard format == "markdown-headers" else {
      throw SettingsError.invalid("file.format \(format) is not supported")
    }
    var arrow = "->"
    if let raw = dict["arrow"] {
      guard let given = raw as? String, given == "->" || given == "→" else {
        throw SettingsError.invalid("file.arrow must be -> or →")
      }
      arrow = given
    }
    let role = try text(dict, "role")
    guard HeaderGrammar.isRole(role) else {
      throw SettingsError.invalid("file.role: \(HeaderGrammar.roleRule)")
    }
    return FileChannel(
      format: format, arrow: arrow, mailbox: try path(dict, "mailbox"),
      role: role, seen: try path(dict, "seen"), lock: try path(dict, "lock"))
  }

  private static func commlineChannel(_ value: Any?) throws -> CommlineChannel? {
    guard let dict = try block(value, "commline") else { return nil }
    return CommlineChannel(
      binary: try path(dict, "binary"), store: try path(dict, "store"),
      principalID: try text(dict, "principal_id"), tokenFile: try path(dict, "token_file"))
  }

  /// A peer of another family shares no mailbox file with the agent: it must be reached through
  /// commline, and the role of its own family's file is never kept, because the agent's own file
  /// channel would take it for the role of a peer of the own family.
  private static func peers(_ value: Any?, ownFamily: String) throws -> [Peer] {
    if value == nil { return [] }
    guard let list = value as? [[String: Any]] else {
      throw SettingsError.invalid("peers must be an array of objects")
    }
    var seen = Set<String>()
    return try list.map { entry in
      let name = try text(entry, "name")
      let family = try entry["family"].map { _ in try text(entry, "family") }
      guard seen.insert("\(family ?? "")/\(name)").inserted else {
        throw SettingsError.invalid("peer \(family.map { "\($0)/" } ?? "")\(name) is listed twice")
      }
      func optional(_ key: String) -> String? {
        guard let value = entry[key] as? String, !value.isEmpty else { return nil }
        return value
      }
      var mode: Mode?
      if let text = optional("mode") {
        guard let parsed = Mode(parsing: text) else {
          throw SettingsError.invalid("peer \(name) has an unknown mode \(text)")
        }
        mode = parsed
      }
      let role = optional("role")
      guard role.map(HeaderGrammar.isRole) ?? true else {
        throw SettingsError.invalid("peer \(name) role: \(HeaderGrammar.roleRule)")
      }
      let foreign = family != nil && family != ownFamily
      if foreign && mode != .commline {
        throw SettingsError.invalid(
          "peer \(name) of family \(family ?? "") must have mode commline: another family is reached through commline only"
        )
      }
      return Peer(
        name: name, role: foreign ? nil : role, principalID: optional("principal_id"),
        mode: mode, family: family)
    }
  }
}

public enum SettingsError: Error, Equatable, CustomStringConvertible {
  case invalid(String)

  public var description: String {
    switch self {
    case .invalid(let reason): return reason
    }
  }
}
