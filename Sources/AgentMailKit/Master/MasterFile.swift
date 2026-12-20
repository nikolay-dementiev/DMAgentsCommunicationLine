import AgentMailDomain
import Foundation

public enum MasterError: Error, Equatable, CustomStringConvertible {
  case invalid(String)

  public var description: String {
    switch self {
    case .invalid(let reason): return "agents_settings.json: \(reason)"
    }
  }
}

/// The master settings file, version 1: one document that holds every agent's mode and channels.
/// The view scripts read it and print each agent's own part; the kit tools change it.
public struct MasterFile: Equatable, Sendable {
  public struct Family: Equatable, Sendable {
    public let observerTokenFile: String?
    public let quietWindowSeconds: Int
    public let retired: Bool
  }

  /// `referenceMs` is the instant the kit recorded when marking began; the proof of a real
  /// facade run must be later than it. `verifiedMs` is set when the proof was accepted.
  public struct Facade: Equatable, Sendable {
    public let referenceMs: Int?
    public let verifiedMs: Int?

    public init(referenceMs: Int?, verifiedMs: Int?) {
      self.referenceMs = referenceMs
      self.verifiedMs = verifiedMs
    }
  }

  public struct Agent: Equatable, Sendable {
    public let name: String
    public let family: String
    public let mode: Mode
    public let stateDir: String
    public let file: AgentSettings.FileChannel?
    public let commline: AgentSettings.CommlineChannel?
    public let facade: Facade?
    /// Agents of other families that this agent may address, by their names in `agents`.
    public let contacts: [String]
  }

  /// The most contacts one agent may list.
  public static let maximumContacts = 64

  public static let defaultQuietWindowSeconds = 600

  public let families: [String: Family]
  public let agents: [String: Agent]
  private let rawData: Data

  var raw: [String: Any] {
    (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any] ?? [:]
  }

  public static func == (lhs: MasterFile, rhs: MasterFile) -> Bool {
    lhs.families == rhs.families && lhs.agents == rhs.agents
  }

  /// The other agents of the same family and the contacts of the agent, as the address book a view
  /// script prints, ordered by family and then by name. A contact shares no mailbox file with the
  /// agent, so it is reached through commline whatever mode it receives on itself.
  public func peers(of name: String) -> [Peer] {
    guard let own = agents[name] else { return [] }
    let contacts = Set(own.contacts)
    return agents.values.filter {
      ($0.family == own.family && $0.name != name) || contacts.contains($0.name)
    }
    .sorted { ($0.family, $0.name) < ($1.family, $1.name) }
    .map {
      Peer(
        name: $0.name, role: $0.family == own.family ? $0.file?.role : nil,
        principalID: $0.commline?.principalID,
        mode: $0.family == own.family ? $0.mode : .commline, family: $0.family)
    }
  }

  public func encoded() throws -> Data {
    try JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys, .prettyPrinted])
  }
}

// MARK: - Parsing

extension MasterFile {
  public static func parse(_ data: Data) throws -> MasterFile {
    guard let object = try? JSONSerialization.jsonObject(with: data),
      let root = object as? [String: Any]
    else { throw MasterError.invalid("the document is not a JSON object") }
    guard let version = root["version"] as? Int, version == 1 else {
      throw MasterError.invalid("version must be 1")
    }
    guard let familyObjects = root["families"] as? [String: Any],
      let agentObjects = root["agents"] as? [String: Any]
    else { throw MasterError.invalid("families and agents must be objects") }
    var families: [String: Family] = [:]
    for (name, value) in familyObjects {
      families[name] = try family(name, value)
    }
    var agents: [String: Agent] = [:]
    for (name, value) in agentObjects {
      agents[name] = try agent(name, value, families: families)
    }
    try checkUniqueness(agents)
    try checkContacts(agents)
    return MasterFile(families: families, agents: agents, rawData: data)
  }

  private static func family(_ name: String, _ value: Any) throws -> Family {
    guard let object = value as? [String: Any] else {
      throw MasterError.invalid("family \(name) must be an object")
    }
    var token: String?
    if let raw = object["observer_token_file"] {
      token = try absolute(raw, "family \(name) observer_token_file")
    }
    var window = defaultQuietWindowSeconds
    if let raw = object["quiet_window_s"] {
      guard let number = raw as? Int, number >= 0, number <= 31_536_000 else {
        throw MasterError.invalid(
          "family \(name) quiet_window_s must be a whole number of seconds, at most one year")
      }
      window = number
    }
    var retired = false
    if let raw = object["retired"] {
      guard let flag = raw as? Bool else {
        throw MasterError.invalid("family \(name) retired must be a boolean")
      }
      retired = flag
    }
    return Family(observerTokenFile: token, quietWindowSeconds: window, retired: retired)
  }

  private static func agent(
    _ name: String, _ value: Any, families: [String: Family]
  ) throws -> Agent {
    guard ViewScript.isSafe(agent: name) else {
      throw MasterError.invalid("agent name \(name) cannot name a settings script")
    }
    guard let object = value as? [String: Any] else {
      throw MasterError.invalid("agent \(name) must be an object")
    }
    guard let familyName = object["family"] as? String, let family = families[familyName] else {
      throw MasterError.invalid("agent \(name) names a family that is not listed")
    }
    guard let modeText = object["mode"] as? String, let mode = Mode(parsing: modeText) else {
      throw MasterError.invalid("agent \(name) has no valid mode")
    }
    let stateDir = try absolute(object["state_dir"] as Any, "agent \(name) state_dir")
    let file = try fileChannel(object["file"], agent: name)
    let commline = try commlineChannel(object["commline"], agent: name)
    let facade = try facadeMarker(object["facade"], agent: name)
    let contacts = try contactNames(object["contacts"], agent: name)
    if (mode == .commline || mode == .dual) && commline == nil {
      throw MasterError.invalid("agent \(name) is \(mode.rawValue) but has no commline channel")
    }
    if (mode == .file || mode == .dual) && file == nil {
      throw MasterError.invalid("agent \(name) is \(mode.rawValue) but has no file channel")
    }
    if family.retired && file != nil {
      throw MasterError.invalid("agent \(name) is in a retired family but has a file channel")
    }
    return Agent(
      name: name, family: familyName, mode: mode, stateDir: stateDir, file: file,
      commline: commline, facade: facade, contacts: contacts)
  }

  private static func contactNames(_ value: Any?, agent: String) throws -> [String] {
    guard let value else { return [] }
    guard let names = value as? [String] else {
      throw MasterError.invalid("agent \(agent) contacts must be a list of agent names")
    }
    return names
  }

  private static func fileChannel(_ value: Any?, agent: String) throws
    -> AgentSettings.FileChannel?
  {
    guard let value, !(value is NSNull) else { return nil }
    guard let object = value as? [String: Any] else {
      throw MasterError.invalid("agent \(agent) file must be an object or null")
    }
    func text(_ key: String) throws -> String {
      guard let found = object[key] as? String, !found.isEmpty else {
        throw MasterError.invalid("agent \(agent) file.\(key) must be a non-empty string")
      }
      return found
    }
    guard try text("format") == "markdown-headers" else {
      throw MasterError.invalid("agent \(agent) file.format must be markdown-headers")
    }
    guard ["->", "→"].contains(try text("arrow")) else {
      throw MasterError.invalid("agent \(agent) file.arrow must be -> or →")
    }
    guard HeaderGrammar.isRole(try text("role")) else {
      throw MasterError.invalid("agent \(agent) file.role: \(HeaderGrammar.roleRule)")
    }
    return AgentSettings.FileChannel(
      format: try text("format"), arrow: try text("arrow"),
      mailbox: try absolute(object["mailbox"] as Any, "agent \(agent) file.mailbox"),
      role: try text("role"),
      seen: try absolute(object["seen"] as Any, "agent \(agent) file.seen"),
      lock: try absolute(object["lock"] as Any, "agent \(agent) file.lock"))
  }

  private static func commlineChannel(_ value: Any?, agent: String) throws
    -> AgentSettings.CommlineChannel?
  {
    guard let value, !(value is NSNull) else { return nil }
    guard let object = value as? [String: Any] else {
      throw MasterError.invalid("agent \(agent) commline must be an object or null")
    }
    guard let principal = object["principal_id"] as? String, !principal.isEmpty else {
      throw MasterError.invalid("agent \(agent) commline.principal_id must be a non-empty string")
    }
    return AgentSettings.CommlineChannel(
      binary: try absolute(object["binary"] as Any, "agent \(agent) commline.binary"),
      store: try absolute(object["store"] as Any, "agent \(agent) commline.store"),
      principalID: principal,
      tokenFile: try absolute(object["token_file"] as Any, "agent \(agent) commline.token_file"))
  }

  private static func facadeMarker(_ value: Any?, agent: String) throws -> Facade? {
    guard let value, !(value is NSNull) else { return nil }
    guard let object = value as? [String: Any] else {
      throw MasterError.invalid("agent \(agent) facade must be an object or null")
    }
    func instant(_ key: String) throws -> Int? {
      guard let raw = object[key] else { return nil }
      guard let number = raw as? Int, number >= 0 else {
        throw MasterError.invalid("agent \(agent) facade.\(key) must be a non-negative integer")
      }
      return number
    }
    let reference = try instant("reference_ms")
    let verified = try instant("verified_ms")
    if let verified {
      guard let reference, verified >= reference else {
        throw MasterError.invalid(
          "agent \(agent) facade.verified_ms needs an earlier or equal reference_ms")
      }
    }
    return Facade(referenceMs: reference, verifiedMs: verified)
  }

  private static func absolute(_ value: Any, _ label: String) throws -> String {
    guard let text = value as? String, text.hasPrefix("/") else {
      throw MasterError.invalid("\(label) must be an absolute path")
    }
    return text
  }

  /// A contact is another agent of the file, of another family, listed once, and reachable through
  /// commline: a peer of another family shares no mailbox file with the agent.
  private static func checkContacts(_ agents: [String: Agent]) throws {
    for agent in agents.values {
      guard agent.contacts.count <= maximumContacts else {
        throw MasterError.invalid(
          "agent \(agent.name) lists more than \(maximumContacts) contacts")
      }
      guard agent.contacts.isEmpty || agent.commline != nil else {
        throw MasterError.invalid(
          "agent \(agent.name) lists contacts but has no commline channel: another family is reached through commline only"
        )
      }
      var seen = Set<String>()
      for name in agent.contacts {
        guard let contact = agents[name] else {
          throw MasterError.invalid(
            "agent \(agent.name) names the contact \(name), who is not listed")
        }
        guard name != agent.name else {
          throw MasterError.invalid("agent \(agent.name) lists itself as a contact")
        }
        guard contact.family != agent.family else {
          throw MasterError.invalid(
            "agent \(agent.name) lists \(name) of its own family; the family is already in its address book"
          )
        }
        guard seen.insert(name).inserted else {
          throw MasterError.invalid("agent \(agent.name) lists the contact \(name) twice")
        }
        guard contact.commline != nil else {
          throw MasterError.invalid(
            "contact \(name) of \(agent.name) has no commline channel: another family is reached through commline only"
          )
        }
      }
    }
  }

  private static func checkUniqueness(_ agents: [String: Agent]) throws {
    var roles = Set<String>()
    var principals = Set<String>()
    for agent in agents.values {
      if let role = agent.file?.role, !roles.insert("\(agent.family)/\(role)").inserted {
        throw MasterError.invalid("two agents of family \(agent.family) share the role \(role)")
      }
      if let principal = agent.commline?.principalID, !principals.insert(principal).inserted {
        throw MasterError.invalid("two agents share the principal id \(principal)")
      }
    }
  }
}

// MARK: - Edits

extension MasterFile {
  /// The document with one agent's mode changed. Fields this version does not know are kept, and
  /// the result is parsed again so that an edit can never produce an invalid document.
  public func settingMode(_ mode: Mode, for agent: String) throws -> Data {
    try editingAgent(agent) { $0["mode"] = mode.rawValue }
  }

  /// The document with `target` added to the contacts of `agent`.
  public func addingContact(_ target: String, to agent: String) throws -> Data {
    guard let own = agents[agent] else { throw MasterError.invalid("no agent named \(agent)") }
    guard agents[target] != nil else { throw MasterError.invalid("no agent named \(target)") }
    guard own.contacts.contains(target) == false else {
      throw MasterError.invalid("\(target) is already a contact of \(agent)")
    }
    return try editingAgent(agent) { $0["contacts"] = own.contacts + [target] }
  }

  /// The document with `target` taken out of the contacts of `agent`.
  public func removingContact(_ target: String, from agent: String) throws -> Data {
    guard let own = agents[agent] else { throw MasterError.invalid("no agent named \(agent)") }
    guard own.contacts.contains(target) else {
      throw MasterError.invalid("\(target) is not a contact of \(agent)")
    }
    let rest = own.contacts.filter { $0 != target }
    return try editingAgent(agent) { $0["contacts"] = rest.isEmpty ? nil : rest }
  }

  /// The document with one agent's facade marker replaced (`nil` removes it).
  func settingFacade(referenceMs: Int?, verifiedMs: Int?, for agent: String) throws -> Data {
    try editingAgent(agent) { entry in
      var marker: [String: Any] = [:]
      if let referenceMs { marker["reference_ms"] = referenceMs }
      if let verifiedMs { marker["verified_ms"] = verifiedMs }
      entry["facade"] = marker.isEmpty ? nil : marker
    }
  }

  /// The document with the family marked retired and every file channel of its agents removed.
  /// The mailbox and cursors are not touched: the file stays as the archive.
  func retiringFamily(_ name: String) throws -> Data {
    guard var all = raw["agents"] as? [String: Any],
      var families = raw["families"] as? [String: Any],
      var family = families[name] as? [String: Any]
    else { throw MasterError.invalid("no family named \(name)") }
    for (agent, value) in all {
      guard var entry = value as? [String: Any], entry["family"] as? String == name else {
        continue
      }
      entry["file"] = nil
      all[agent] = entry
    }
    family["retired"] = true
    families[name] = family
    var root = raw
    root["agents"] = all
    root["families"] = families
    return try validated(root)
  }

  func editingAgent(_ name: String, _ change: (inout [String: Any]) -> Void) throws -> Data {
    guard var all = raw["agents"] as? [String: Any], var entry = all[name] as? [String: Any]
    else { throw MasterError.invalid("no agent named \(name)") }
    change(&entry)
    all[name] = entry
    var root = raw
    root["agents"] = all
    return try validated(root)
  }

  func validated(_ root: [String: Any]) throws -> Data {
    let data = try JSONSerialization.data(
      withJSONObject: root, options: [.sortedKeys, .prettyPrinted])
    _ = try MasterFile.parse(data)
    return data
  }
}

// MARK: - View document

extension MasterFile {
  /// The document the view script of `agent` prints: that agent's own channels and the address
  /// book of its family. The script and this builder must agree, and a test holds them to it.
  public func viewDocument(for name: String) throws -> Data {
    guard let agent = agents[name] else { throw MasterError.invalid("no agent named \(name)") }
    func file(_ channel: AgentSettings.FileChannel?) -> Any {
      guard let channel else { return NSNull() }
      return [
        "format": channel.format, "arrow": channel.arrow, "mailbox": channel.mailbox,
        "role": channel.role, "seen": channel.seen, "lock": channel.lock,
      ]
    }
    func commline(_ channel: AgentSettings.CommlineChannel?) -> Any {
      guard let channel else { return NSNull() }
      return [
        "binary": channel.binary, "store": channel.store, "principal_id": channel.principalID,
        "token_file": channel.tokenFile,
      ]
    }
    let peers: [[String: Any]] = self.peers(of: name).map { peer in
      var entry: [String: Any] = ["name": peer.name, "mode": peer.mode?.rawValue ?? ""]
      if let family = peer.family { entry["family"] = family }
      if let role = peer.role { entry["role"] = role }
      if let principal = peer.principalID { entry["principal_id"] = principal }
      return entry
    }
    let document: [String: Any] = [
      "version": 1, "agent": name, "family": agent.family, "mode": agent.mode.rawValue,
      "state_dir": agent.stateDir, "file": file(agent.file), "commline": commline(agent.commline),
      "peers": peers,
    ]
    return try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
  }
}
