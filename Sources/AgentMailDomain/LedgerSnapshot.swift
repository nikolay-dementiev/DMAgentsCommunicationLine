/// What the ledger says is handled, and how much of it could not be read.
public struct LedgerSnapshot: Sendable, Equatable {
  public let handled: Set<String>
  /// Lines that were skipped (not JSON, torn at the end, unknown version).
  public let unreadableLines: Int
  /// Set when the file as a whole could not be read; every item is then shown as unhandled.
  public let unreadableReason: String?

  public init(handled: Set<String>, unreadableLines: Int = 0, unreadableReason: String? = nil) {
    self.handled = handled
    self.unreadableLines = unreadableLines
    self.unreadableReason = unreadableReason
  }

  public static let empty = LedgerSnapshot(handled: [])

  public func contains(_ key: ItemKey) -> Bool { handled.contains(key.ledgerValue) }

  public var isDegraded: Bool { unreadableLines > 0 || unreadableReason != nil }
}
