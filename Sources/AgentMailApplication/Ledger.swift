import AgentMailDomain

/// The record of items the agent has handled. A key in it is never shown again.
public protocol Ledger: Sendable {
  /// Never throws: a corrupt or unreadable ledger fails toward showing items, and says so.
  func snapshot() -> LedgerSnapshot
  /// Durable (fsync'd) before it returns.
  func markHandled(_ key: ItemKey) throws
}
