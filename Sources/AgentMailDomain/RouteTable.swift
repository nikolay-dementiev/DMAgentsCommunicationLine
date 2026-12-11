/// Maps the recipient's mode to the channels a send goes to.
public enum RouteTable {
  /// The ordered channels a send to a peer in `mode` is written to.
  public static func route(for mode: Mode?) -> [ChannelID] {
    switch mode {
    case .some(.file), .none: return [.file]
    case .some(.dual): return [.file, .commline]
    case .some(.commline): return [.commline]
    }
  }

  /// Channels to try when every route channel failed: those the peer has an identity on,
  /// that the sender is configured for, and that are not already on the route.
  public static func failover(
    for peer: Peer, route: [ChannelID], configured: Set<ChannelID>
  ) -> [ChannelID] {
    ChannelID.allCases.filter { channel in
      guard configured.contains(channel), !route.contains(channel) else { return false }
      switch channel {
      case .file: return peer.role != nil
      case .commline: return peer.principalID != nil
      }
    }
  }
}
