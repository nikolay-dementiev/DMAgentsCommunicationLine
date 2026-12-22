import CommunicationLineInstall
import CommunicationLineWire
import Foundation

/// The steps of a plan that the running service does, as the owner. The token is sent to the
/// service and kept nowhere else.
struct ApplyStoreSteps {
  let layout: HostLayout
  let connect: (String) -> any ServiceConnection
  let token: String

  /// Makes the agent of an `agent add` step and returns its principal. `again` says that an
  /// earlier run began this step, so what it left of the agent is switched off first: only the
  /// principals in `shown`, which the person saw.
  func addAgent(_ words: [String], again: Bool, shown: Set<String>) throws -> String {
    let request = Self.request(words)
    if again { try clear(request, shown: shown) }
    return try AgentSetup(
      layout: layout, storeFolder: layout.storeFolder,
      manifest: FileManifestListing(manifestURL: layout.manifestURL), connect: connect
    ).add(request, ownerToken: token).principalID
  }

  /// Adds the grant of a `grant add` step, unless the store holds it. True when it was added now.
  func grant(_ words: [String], principals: [String: String]) throws -> Bool {
    func principal(_ option: String) throws -> String {
      let placeholder = Self.value(option, words)
      let name = String(placeholder.dropFirst("<principal:".count).dropLast())
      guard let id = principals[name] else {
        throw ApplyIncomplete(reason: "no principal was recorded for \(name)")
      }
      return id
    }
    var arguments: [String: WireValue] = [
      "reader_kind": .string("principal"),
      "reader": .string(try principal("--reader-principal")),
    ]
    if let family = Self.option("--target-family", words) {
      arguments["target_kind"] = .string("family")
      arguments["target"] = .string(family)
    } else {
      arguments["target_kind"] = .string("principal")
      arguments["target"] = .string(try principal("--target-principal"))
    }
    let held = try list("grant.list", "grants").contains { grant in
      grant["revoked"] != .bool(true) && arguments.allSatisfy { grant[$0.key] == $0.value }
    }
    if !held { try call("grant.add", arguments) }
    return !held
  }

  /// `rule add <from> <to>`. True when the rule was added now.
  func allow(_ words: [String]) throws -> Bool {
    guard words.count > 3 else { throw ApplyIncomplete(reason: "a rule step names no groups") }
    let arguments: [String: WireValue] = ["from": .string(words[2]), "to": .string(words[3])]
    let held = try list("rule.list", "rules").contains { rule in
      arguments.allSatisfy { rule[$0.key] == $0.value }
    }
    if !held { try call("rule.add", arguments) }
    return !held
  }

  // MARK: - Taking back

  /// The enabled principals of the family and name of this step.
  func enabled(_ words: [String]) throws -> [String] {
    try principals(of: Self.request(words)).filter(\.enabled).map(\.id)
  }

  func enabledPrincipals() throws -> [(id: String, family: String)] {
    try list("principal.list", "principals").compactMap { principal in
      guard principal["enabled"] != .bool(false), case .string(let id)? = principal["id"],
        case .string(let family)? = principal["family"]
      else { return nil }
      return (id, family)
    }
  }

  /// The grants in force of a principal on that target.
  func grants(reader: String, kind: String, target: String) throws -> [Int64] {
    try list("grant.list", "grants").compactMap { grant in
      guard grant["revoked"] != .bool(true), grant["reader_kind"] == .string("principal"),
        grant["reader"] == .string(reader), grant["target_kind"] == .string(kind),
        grant["target"] == .string(target), case .integer(let id)? = grant["id"]
      else { return nil }
      return id
    }
  }

  func holdsRule(from: String, to: String) throws -> Bool {
    try list("rule.list", "rules").contains {
      $0["from"] == .string(from) && $0["to"] == .string(to)
    }
  }

  func revoke(_ grant: Int64) throws { try call("grant.revoke", ["id": .integer(grant)]) }

  func removeRule(from: String, to: String) throws {
    try call("rule.remove", ["from": .string(from), "to": .string(to)])
  }

  func disable(_ principal: String) throws {
    try call("principal.disable", ["principal": .string(principal)])
  }

  // MARK: - What an earlier run left

  /// The principals a stopped run may have left of the agent of this step: those of its family
  /// and name that are enabled, or that its command file names.
  func leftovers(_ words: [String]) throws -> [String] {
    let request = Self.request(words)
    let text = try commandFile(of: request).map { try String(contentsOf: $0, encoding: .utf8) }
    return try principals(of: request).filter { principal in
      principal.enabled || text?.contains(principal.id) == true
    }.map(\.id)
  }

  /// The principals the record names, each still enabled and still that agent.
  func recorded(_ made: [(words: [String], id: String)]) throws -> [String: String] {
    var principals: [String: String] = [:]
    for (words, id) in made {
      let request = Self.request(words)
      guard try self.principals(of: request).contains(where: { $0.id == id && $0.enabled })
      else {
        throw ApplyIncomplete(
          reason: "principal \(id), recorded for \(request.name), is not that enabled agent")
      }
      principals[request.name] = id
    }
    return principals
  }

  /// Disables what a stopped run left and removes the command file that names it. Nothing is
  /// deleted from the store.
  private func clear(_ request: AgentRequest, shown: Set<String>) throws {
    let found = try principals(of: request)
    if let unseen = found.first(where: { $0.enabled && !shown.contains($0.id) }) {
      throw ApplyIncomplete(
        reason: "principal \(unseen.id) of \(request.name) was not on the screen")
    }
    for principal in found where principal.enabled {
      try call("principal.disable", ["principal": .string(principal.id)])
    }
    guard let file = commandFile(of: request) else { return }
    let text = try String(contentsOf: file, encoding: .utf8)
    if found.contains(where: { shown.contains($0.id) && text.contains($0.id) }) {
      try FileManager.default.removeItem(at: file)
    }
  }

  private func commandFile(of request: AgentRequest) -> URL? {
    let file = AgentSetup.commandFile(named: request.name, in: layout)
    guard request.client != nil, FileManager.default.fileExists(atPath: file.path) else {
      return nil
    }
    return file
  }

  private func principals(of request: AgentRequest) throws -> [(id: String, enabled: Bool)] {
    try list("principal.list", "principals").compactMap { principal in
      guard principal["family"] == .string(request.family),
        principal["name"] == .string(request.name), case .string(let id)? = principal["id"]
      else { return nil }
      return (id, principal["enabled"] != .bool(false))
    }
  }

  private static func request(_ words: [String]) -> AgentRequest {
    AgentRequest(
      family: value("--family", words), role: option("--role", words),
      name: value("--name", words),
      client: option("--client", words).flatMap(AgentClient.init))
  }

  // MARK: - The service

  @discardableResult
  private func call(_ operation: String, _ arguments: [String: WireValue] = [:]) throws
    -> WireValue
  {
    let response = try connect(layout.socketURL.path).exchange(
      WireRequest(token: token, operation: operation, arguments: arguments))
    if let failure = response.failure {
      throw ApplyIncomplete(
        reason: "\(operation) was refused: \(failure.code.rawValue): \(failure.message)")
    }
    return response.result ?? .object([:])
  }

  private func list(_ operation: String, _ key: String) throws -> [[String: WireValue]] {
    guard case .object(let fields) = try call(operation), case .array(let items)? = fields[key]
    else { throw ApplyIncomplete(reason: "\(operation) answered without \(key)") }
    return items.compactMap { if case .object(let item) = $0 { item } else { nil } }
  }

  // MARK: - Words of a step

  static func option(_ name: String, _ words: [String]) -> String? {
    guard let index = words.firstIndex(of: name), index + 1 < words.count else { return nil }
    return words[index + 1]
  }

  static func value(_ name: String, _ words: [String]) -> String {
    option(name, words) ?? ""
  }
}
