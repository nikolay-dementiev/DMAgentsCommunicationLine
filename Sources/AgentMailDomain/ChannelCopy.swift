/// One copy of a mail item as found on one channel.
public struct ChannelCopy: Sendable, Equatable {
  public let channel: ChannelID
  public let key: ItemKey
  /// The reference the channel needs to read or acknowledge this copy (a line number, a message id).
  public let reference: String
  /// The sender as the address book resolves it, otherwise the raw header text or id.
  public let from: String
  /// `true` when `from` was resolved through the address book.
  public let fromResolved: Bool
  public let tag: String
  public let subject: String
  public let receivedMs: Int
  /// `nil` until the copy has been read.
  public let body: String?
  /// `false` for a header the parser could not read.
  public let parsed: Bool

  public init(
    channel: ChannelID, key: ItemKey, reference: String, from: String, fromResolved: Bool,
    tag: String, subject: String, receivedMs: Int, body: String?, parsed: Bool,
    keySender: String? = nil
  ) {
    self.channel = channel
    // Every copy knows its sender: a channel cannot forget to bind the key to it. `keySender`
    // differs from `from` only where the channel cannot vouch for the name it shows.
    self.key = key.isPositional ? key : ItemKey(mailID: key.value, sender: keySender ?? from)
    self.reference = reference
    self.from = from
    self.fromResolved = fromResolved
    self.tag = tag
    self.subject = subject
    self.receivedMs = receivedMs
    self.body = body
    self.parsed = parsed
  }
}
