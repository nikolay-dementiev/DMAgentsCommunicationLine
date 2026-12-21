import Foundation

/// What belongs to one agent alone. Names and paths are compared without case, as the usual macOS
/// volume does, and existing files also by their identity.
enum AgentOwnership {
  /// One file or folder under two spellings.
  static func samePath(_ first: String, _ second: String) -> Bool {
    let plain = { (path: String) in (path as NSString).standardizingPath.lowercased() }
    if plain(first) == plain(second) { return true }
    var one = stat()
    var two = stat()
    return stat(first, &one) == 0 && stat(second, &two) == 0 && one.st_dev == two.st_dev
      && one.st_ino == two.st_ino
  }

  /// The refusal when `name` with these fields would take something of another agent.
  static func refusal(of name: String, fields: [String: Any], in master: MasterFile)
    -> KitFailure?
  {
    if let twin = master.agents.keys.first(where: {
      $0 != name && $0.lowercased() == name.lowercased()
    }) {
      return KitFailure(
        code: "agent_exists", message: "\(twin) is there: names differ by more than case")
    }
    let others = master.agents.values.filter { $0.name != name }.sorted { $0.name < $1.name }
    if let stateDir = fields["state_dir"] as? String,
      let other = others.first(where: { samePath($0.stateDir, stateDir) })
    {
      return KitFailure(
        code: "state_dir_taken", message: "\(stateDir) is the state folder of \(other.name)")
    }
    if let seen = (fields["file"] as? [String: String])?["seen"],
      let other = others.first(where: { $0.file.map { samePath($0.seen, seen) } ?? false })
    {
      return KitFailure(code: "role_taken", message: "\(seen) is the cursor of \(other.name)")
    }
    if let token = (fields["commline"] as? [String: String])?["token_file"] {
      let taken =
        others.compactMap { $0.commline?.tokenFile }
        + master.families.values.compactMap(\.observerTokenFile)
      if taken.contains(where: { samePath($0, token) }) {
        return KitFailure(code: "token_file_taken", message: "\(token) already serves another")
      }
    }
    return nil
  }
}
