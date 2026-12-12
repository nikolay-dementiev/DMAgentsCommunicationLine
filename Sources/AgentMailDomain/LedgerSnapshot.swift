/// What the ledger says is handled, and how much of it could not be read.
public struct LedgerSnapshot: Sendable, Equatable {
  /// Records without a sender, as earlier versions wrote them: each matches its key from anyone.
  public let handled: Set<String>
  /// Records that name the sender, each as `bound(_:sender:)`.
  public let handledFrom: Set<String>
  /// Lines that were skipped (not JSON, torn at the end, unknown version).
  public let unreadableLines: Int
  /// Set when the file as a whole could not be read; every item is then shown as unhandled.
  public let unreadableReason: String?

  public init(
    handled: Set<String>, handledFrom: Set<String> = [], unreadableLines: Int = 0,
    unreadableReason: String? = nil
  ) {
    self.handled = handled
    self.handledFrom = handledFrom
    self.unreadableLines = unreadableLines
    self.unreadableReason = unreadableReason
  }

  public static let empty = LedgerSnapshot(handled: [])

  public static func bound(_ ledgerValue: String, sender: String) -> String {
    "\(ledgerValue)\n\(sender)"
  }

  public func contains(_ key: ItemKey) -> Bool {
    if handled.contains(key.ledgerValue) { return true }
    guard let sender = key.sender else { return false }
    return handledFrom.contains(Self.bound(key.ledgerValue, sender: sender))
  }

  /// This snapshot with `key` handled too, as a record written now would be.
  public func adding(_ key: ItemKey) -> LedgerSnapshot {
    var plain = handled
    var from = handledFrom
    if let sender = key.sender {
      from.insert(Self.bound(key.ledgerValue, sender: sender))
    } else {
      plain.insert(key.ledgerValue)
    }
    return LedgerSnapshot(
      handled: plain, handledFrom: from, unreadableLines: unreadableLines,
      unreadableReason: unreadableReason)
  }

  public var isEmpty: Bool { handled.isEmpty && handledFrom.isEmpty }

  public var isDegraded: Bool { unreadableLines > 0 || unreadableReason != nil }
}
