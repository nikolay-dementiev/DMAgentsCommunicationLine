/// The identity of a mail item across channels.
///
/// An item with a Mail-Id is keyed by it together with its sender: the store lets two senders use
/// one Mail-Id, so the Mail-Id alone never identifies a message. A legacy file entry or an unparsed
/// header has no Mail-Id and is keyed by its position (`file:<line>:<hash8>`).
public struct ItemKey: Hashable, Sendable, Codable, CustomStringConvertible {
  /// The text shown to people and accepted by `read` and `ack`.
  public let value: String
  /// Who sent the message, when the key names a Mail-Id and the sender is known.
  public let sender: String?

  public init(mailID: String, sender: String? = nil) {
    self.value = mailID.lowercased()
    self.sender = sender
  }

  public init(filePosition line: Int, headerHash: String) {
    self.value = "file:\(line):\(headerHash)"
    self.sender = nil
  }

  /// Parses user input; any non-empty text is a key (an unknown one is refused later).
  /// `<mail-id>@<sender>` names the message of one sender.
  public init?(parsing text: String) {
    guard !text.isEmpty, !text.contains(where: \.isNewline) else { return nil }
    if text.hasPrefix("file:") {
      self.value = text
      self.sender = nil
      return
    }
    let parts = text.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
    guard let first = parts.first, !first.isEmpty else { return nil }
    self.value = first.lowercased()
    self.sender = parts.count == 2 ? String(parts[1]) : nil
  }

  /// The form that names the sender too, used where one Mail-Id has several senders.
  public var qualified: String { sender.map { "\(value)@\($0)" } ?? value }

  public var isPositional: Bool { value.hasPrefix("file:") }

  /// The form written to the ledger.
  public var ledgerValue: String { isPositional ? "pos:\(value)" : "mid:\(value)" }

  public var description: String { value }
}
