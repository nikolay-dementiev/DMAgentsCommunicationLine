/// An item as the user sees it: every copy of one Mail-Id, merged by key and never by content.
public struct MergedItem: Sendable, Equatable {
  public let key: ItemKey
  public let copies: [ChannelCopy]
  public let conflict: Bool
  /// What a person types to name this item: the Mail-Id, with the sender when several senders
  /// used it.
  public let shownKey: String

  public init(key: ItemKey, copies: [ChannelCopy], conflict: Bool, shownKey: String? = nil) {
    self.key = key
    self.shownKey = shownKey ?? key.value
    self.copies = copies
    self.conflict = conflict
  }

  public var channels: [ChannelID] { copies.map(\.channel) }
  /// The commline service authenticated the sender of a commline copy; file headers are claims.
  public var verified: Bool { copies.contains { $0.channel == .commline } }
  public var unparsed: Bool { copies.contains { !$0.parsed } }
  public var receivedMs: Int { copies.map(\.receivedMs).min() ?? 0 }
  public var primary: ChannelCopy { copies[0] }
  /// The sender to show. A name the file header claims for nobody known gives way to the sender
  /// that commline authenticated, so that `verified` speaks about the name beside it.
  public var from: String {
    if primary.fromResolved { return primary.from }
    return copies.first { $0.channel == .commline }?.from ?? primary.from
  }
}
