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
  /// The copy whose sender, tag and subject are shown. Where the file header names nobody known,
  /// they are those commline authenticated, so that `verified` speaks about what stands beside it.
  public var shown: ChannelCopy {
    if primary.fromResolved { return primary }
    return copies.first { $0.channel == .commline } ?? primary
  }
}
