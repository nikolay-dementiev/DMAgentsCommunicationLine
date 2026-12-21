import Foundation

/// Adds or removes one agent in the master document.
public enum MasterEdit {
  /// Whether `to` differs from `from` only in the agent `agent` and the family `family`.
  public static func changesOnly(agent: String, family: String, from: Data, to: Data) -> Bool {
    false
  }
}
