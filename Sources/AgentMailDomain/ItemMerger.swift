import Foundation

/// Merges copies of items from several channels.
public enum ItemMerger {
  /// Groups copies by key, oldest first. A group is a conflict when its copies disagree.
  public static func merge(_ copies: [ChannelCopy]) -> [MergedItem] {
    var order: [ItemKey] = []
    var groups: [ItemKey: [ChannelCopy]] = [:]
    for copy in copies {
      if groups[copy.key] == nil { order.append(copy.key) }
      groups[copy.key, default: []].append(copy)
    }
    let items = order.map { key -> MergedItem in
      let sorted = (groups[key] ?? []).sorted { channelRank($0.channel) < channelRank($1.channel) }
      return MergedItem(key: key, copies: sorted, conflict: disagree(sorted))
    }
    return items.sorted {
      ($0.receivedMs, $0.key.value) < ($1.receivedMs, $1.key.value)
    }
  }

  /// Trailing whitespace and line-ending differences are not a disagreement.
  public static func normalize(_ body: String) -> String {
    var text = body.replacingOccurrences(of: "\r\n", with: "\n")
    while let last = text.last, last.isWhitespace { text.removeLast() }
    return text
  }

  private static func channelRank(_ channel: ChannelID) -> Int {
    channel == .file ? 0 : 1
  }

  private static func disagree(_ copies: [ChannelCopy]) -> Bool {
    guard let first = copies.first else { return false }
    for other in copies.dropFirst() {
      if other.tag != first.tag || other.subject != first.subject { return true }
      if first.fromResolved && other.fromResolved && first.from != other.from { return true }
      if let a = first.body, let b = other.body, normalize(a) != normalize(b) { return true }
    }
    return false
  }
}
