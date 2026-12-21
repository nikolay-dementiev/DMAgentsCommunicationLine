import Foundation

/// Adds or removes one agent in the master document. Fields the kit does not know are kept.
public enum MasterEdit {
  static func adding(
    _ name: String, fields: [String: Any], family: String, observerToken: String?,
    to master: MasterFile
  ) throws -> Data {
    var root = master.raw
    var agents = root["agents"] as? [String: Any] ?? [:]
    var families = root["families"] as? [String: Any] ?? [:]
    var entry = families[family] as? [String: Any] ?? [:]
    if let observerToken { entry["observer_token_file"] = observerToken }
    families[family] = entry
    agents[name] = fields
    root["agents"] = agents
    root["families"] = families
    return try encode(root)
  }

  static func removing(_ name: String, from master: MasterFile) throws -> Data {
    var root = master.raw
    var agents = root["agents"] as? [String: Any] ?? [:]
    agents[name] = nil
    root["agents"] = agents
    return try encode(root)
  }

  private static func encode(_ root: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .prettyPrinted])
  }

  /// Whether `to` differs from `from` only in the agent `agent` and in its family `family` being
  /// new, or gaining an observer token file.
  public static func changesOnly(agent: String, family: String, from: Data, to: Data) -> Bool {
    guard var old = object(from), var new = object(to) else { return false }
    var oldAgents = old["agents"] as? [String: Any] ?? [:]
    var newAgents = new["agents"] as? [String: Any] ?? [:]
    var oldFamilies = old["families"] as? [String: Any] ?? [:]
    var newFamilies = new["families"] as? [String: Any] ?? [:]
    oldAgents[agent] = nil
    newAgents[agent] = nil
    let before = oldFamilies.removeValue(forKey: family) as? [String: Any]
    var after = newFamilies.removeValue(forKey: family) as? [String: Any]
    if before?["observer_token_file"] == nil { after?["observer_token_file"] = nil }
    if let before {
      guard let after, NSDictionary(dictionary: before).isEqual(to: after) else { return false }
    } else if let after, !after.isEmpty {
      return false
    }
    old["agents"] = oldAgents
    new["agents"] = newAgents
    old["families"] = oldFamilies
    new["families"] = newFamilies
    return NSDictionary(dictionary: old).isEqual(to: new)
  }

  private static func object(_ data: Data) -> [String: Any]? {
    do {
      return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    } catch {
      return nil
    }
  }
}
