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
  /// earlier run began this step, so what it left of the agent is switched off first.
  func addAgent(_ words: [String], again: Bool) throws -> String {
    let request = AgentRequest(
      family: Self.value("--family", words), role: Self.option("--role", words),
      name: Self.value("--name", words),
      client: Self.option("--client", words).flatMap(AgentClient.init))
    if again { try clear(request) }
    return try AgentSetup(
      layout: layout, storeFolder: layout.storeFolder,
      manifest: FileManifestListing(manifestURL: layout.manifestURL), connect: connect
    ).add(request, ownerToken: token).principalID
  }

  /// Adds the grant of a `grant add` step, unless the store holds it from an earlier run.
  func grant(_ words: [String], principals: [String: String]) throws {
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
  }

  /// `rule add <from> <to>`
  func allow(_ words: [String]) throws {
    guard words.count > 3 else { throw ApplyIncomplete(reason: "a rule step names no groups") }
    let arguments: [String: WireValue] = ["from": .string(words[2]), "to": .string(words[3])]
    let held = try list("rule.list", "rules").contains { rule in
      arguments.allSatisfy { rule[$0.key] == $0.value }
    }
    if !held { try call("rule.add", arguments) }
  }

  // MARK: - What an earlier run left

  /// Disables the principals of this family and name and removes the command file that names one
  /// of them. Nothing is deleted from the store.
  private func clear(_ request: AgentRequest) throws {
    var ids: [String] = []
    for principal in try list("principal.list", "principals")
    where principal["family"] == .string(request.family)
      && principal["name"] == .string(request.name)
    {
      guard case .string(let id)? = principal["id"] else { continue }
      ids.append(id)
      if principal["enabled"] != .bool(false) {
        try call("principal.disable", ["principal": .string(id)])
      }
    }
    let file = AgentSetup.commandFile(named: request.name, in: layout)
    guard request.client != nil, FileManager.default.fileExists(atPath: file.path) else { return }
    let text = try String(contentsOf: file, encoding: .utf8)
    if ids.contains(where: text.contains) { try FileManager.default.removeItem(at: file) }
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
