/// The identity of a mail item across channels.
///
/// An item with a Mail-Id is keyed by it. A legacy file entry or an unparsed header has no Mail-Id
/// and is keyed by its position (`file:<line>:<hash8>`).
public struct ItemKey: Hashable, Sendable, Codable, CustomStringConvertible {
  /// The text shown to people and accepted by `read` and `ack`.
  public let value: String

  public init(mailID: String) {
    self.value = mailID.lowercased()
  }

  public init(filePosition line: Int, headerHash: String) {
    self.value = "file:\(line):\(headerHash)"
  }

  /// Parses user input; any non-empty text is a key (an unknown one is refused later).
  public init?(parsing text: String) {
    guard !text.isEmpty, !text.contains(where: \.isNewline) else { return nil }
    self.value = text.hasPrefix("file:") ? text : text.lowercased()
  }

  public var isPositional: Bool { value.hasPrefix("file:") }

  /// The form written to the ledger.
  public var ledgerValue: String { isPositional ? "pos:\(value)" : "mid:\(value)" }

  public var description: String { value }
}
