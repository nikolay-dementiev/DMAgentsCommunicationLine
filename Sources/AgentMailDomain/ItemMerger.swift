import Foundation

/// Merges copies of items from several channels.
public enum ItemMerger {
  /// Groups copies by key. A group is a conflict when its copies disagree.
  ///
  /// A file copy names its header line, which places the item whichever channel is listed first. The
  /// copies of commline must come in the order of the service.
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
    return ordered(items)
  }

  /// Items with a file copy keep the order of its lines, the only one in which its cursor can be
  /// moved. The others are ordered by their time and placed among them, the file item first when
  /// the times are equal. `items` come in the order their first copy was given, which decides
  /// between commline items of one moment.
  private static func ordered(_ items: [MergedItem]) -> [MergedItem] {
    let inFile = items.enumerated()
      .filter { $0.element.channels.contains(.file) }
      .sorted { (line(of: $0.element), $0.offset) < (line(of: $1.element), $1.offset) }
      .map(\.element)
    let others = items.enumerated()
      .filter { !$0.element.channels.contains(.file) }
      .sorted { ($0.element.receivedMs, $0.offset) < ($1.element.receivedMs, $1.offset) }
      .map(\.element)
    var result: [MergedItem] = []
    var next = others.startIndex
    for item in inFile {
      while next < others.endIndex, others[next].receivedMs < item.receivedMs {
        result.append(others[next])
        next += 1
      }
      result.append(item)
    }
    return result + others[next...]
  }

  private static func line(of item: MergedItem) -> Int {
    item.copies.filter { $0.channel == .file }.compactMap { Int($0.reference) }.min() ?? .max
  }

  /// Names each item so that it can be told apart: the sender is added where a Mail-Id occurs for
  /// more than one of the items.
  public static func naming(_ items: [MergedItem]) -> [MergedItem] {
    var uses: [String: Int] = [:]
    for item in items { uses[item.key.value, default: 0] += 1 }
    return items.map { item in
      MergedItem(
        key: item.key, copies: item.copies, conflict: item.conflict,
        shownKey: (uses[item.key.value] ?? 0) > 1 ? item.key.qualified : item.key.value)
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
      if let a = first.body, let b = other.body, normalize(a) != normalize(b) { return true }
    }
    return false
  }
}
