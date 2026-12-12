/// An item as the user sees it: every copy of one Mail-Id, merged by key and never by content.
public struct MergedItem: Sendable, Equatable {
  public let key: ItemKey
  public let copies: [ChannelCopy]
  public let conflict: Bool

  public init(key: ItemKey, copies: [ChannelCopy], conflict: Bool) {
    self.key = key
    self.copies = copies
    self.conflict = conflict
  }

  public var channels: [ChannelID] { copies.map(\.channel) }
  /// The commline service authenticated the sender of a commline copy; file headers are claims.
  public var verified: Bool { copies.contains { $0.channel == .commline } }
  public var unparsed: Bool { copies.contains { !$0.parsed } }
  public var receivedMs: Int { copies.map(\.receivedMs).min() ?? 0 }
  public var primary: ChannelCopy { copies[0] }
}
