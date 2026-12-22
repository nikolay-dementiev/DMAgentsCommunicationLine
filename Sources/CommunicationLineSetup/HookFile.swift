import Foundation

/// Adds one entry to `hooks.<event>` of a client's settings and takes it out again, by splicing
/// text, so that every other byte of the file stays.
public enum HookFile {
  public enum Refusal: Error, Equatable {
    case notJSON, repeatedKey, tooDeep, notAnObject, otherShape, entryNotAlone
  }

  /// What the addition made besides the entry itself, so that taking it out removes that too.
  public enum Container: String, Sendable {
    case hooks, event
  }

  public struct Change: Equatable, Sendable {
    public let data: Data
    public let made: [Container]

    public init(data: Data, made: [Container]) {
      self.data = data
      self.made = made
    }
  }

  /// Entries added one after another are taken out in the reverse order, so that the containers
  /// the first of them made can go.
  public static func adding(_ entry: Data, to data: Data, event: String) throws -> Change {
    // Offsets count from the start, which a slice does not.
    let data = Data(data)
    let spans = try JSONSpans(data)
    guard spans.root.kind == .object, let added = JSONSpans.value(entry) else {
      throw Refusal.notAnObject
    }
    let text = String(decoding: entry, as: UTF8.self)
    let new: Data
    var made: [Container] = []
    if let hooks = spans.child("hooks", of: spans.root) {
      guard spans.nodes[hooks].kind == .object else { throw Refusal.otherShape }
      if let list = spans.child(event, of: spans.nodes[hooks]) {
        guard spans.nodes[list].kind == .array else { throw Refusal.otherShape }
        new = insert(text, into: spans.nodes[list], of: spans, data: data)
      } else {
        new = insert("\(quoted(event)):[\(text)]", into: spans.nodes[hooks], of: spans, data: data)
        made = [.event]
      }
    } else {
      new = insert(
        "\"hooks\":{\(quoted(event)):[\(text)]}", into: spans.root, of: spans, data: data)
      made = [.hooks, .event]
    }
    try prove(new, is: data, changedBy: added, event: event, adding: true)
    // What could not be read again could not be taken out.
    _ = try JSONSpans(new)
    return Change(data: new, made: made)
  }

  public static func removing(_ entry: Data, from change: Change, event: String) throws -> Data {
    let data = Data(change.data)
    let spans = try JSONSpans(data)
    guard spans.root.kind == .object, let wanted = JSONSpans.value(entry) as? NSObject,
      let hooks = spans.child("hooks", of: spans.root),
      let list = spans.child(event, of: spans.nodes[hooks]), spans.nodes[list].kind == .array
    else { throw Refusal.entryNotAlone }
    let equal = spans.nodes[list].items.indices.filter { index in
      let node = spans.nodes[spans.nodes[list].items[index].value]
      return (JSONSpans.value(data.subdata(in: node.start..<node.end)) as? NSObject) == wanted
    }
    guard equal.count == 1, let position = equal.first else { throw Refusal.entryNotAlone }
    var new = cut(position, of: spans.nodes[list], of: spans, data: data)
    try prove(new, is: data, changedBy: wanted, event: event, adding: false)
    // A container goes only when the addition made it and nothing is left in it.
    for container in [Container.event, .hooks] where change.made.contains(container) {
      let now = try JSONSpans(new)
      guard let hooks = now.child("hooks", of: now.root) else { break }
      let parent = container == .event ? now.nodes[hooks] : now.root
      let name = container == .event ? event : "hooks"
      guard let position = parent.items.firstIndex(where: { $0.key == name }),
        now.nodes[parent.items[position].value].items.isEmpty
      else { break }
      new = cut(position, of: parent, of: now, data: new)
    }
    return new
  }

  // MARK: - Splicing

  /// Puts `text` last into the container, set off as the last item there is.
  private static func insert(
    _ text: String, into node: JSONSpans.Node, of spans: JSONSpans, data: Data
  ) -> Data {
    var new = data
    guard let last = node.items.last else {
      new.insert(contentsOf: Data(text.utf8), at: node.start + 1)
      return new
    }
    var before = last.start
    while before > 0, [9, 10, 13, 32].contains(data[before - 1]) { before -= 1 }
    let space = data.subdata(in: before..<last.start)
    var piece = Data(",".utf8)
    if space.contains(10) { piece.append(space) }
    piece.append(Data(text.utf8))
    new.insert(contentsOf: piece, at: spans.nodes[last.value].end)
    return new
  }

  /// Takes one item out with one comma: the one before it, or the one after the first.
  private static func cut(
    _ position: Int, of node: JSONSpans.Node, of spans: JSONSpans, data: Data
  ) -> Data {
    let item = node.items[position]
    var range = item.start..<spans.nodes[item.value].end
    if position > 0 {
      range = spans.nodes[node.items[position - 1].value].end..<range.upperBound
    } else if node.items.count > 1 {
      range = range.lowerBound..<node.items[1].start
    }
    var new = data
    new.removeSubrange(range)
    return new
  }

  private static func quoted(_ name: String) -> String { "\"\(name)\"" }

  /// What the new bytes mean has to be the old meaning with this one entry more or less.
  private static func prove(
    _ new: Data, is old: Data, changedBy entry: Any, event: String, adding: Bool
  ) throws {
    guard let before = JSONSpans.value(old) as? [String: Any],
      let after = JSONSpans.value(new) as? NSObject
    else { throw Refusal.notJSON }
    var expected = before
    var hooks = expected["hooks"] as? [String: Any] ?? [:]
    var list = hooks[event] as? [Any] ?? []
    if adding {
      list.append(entry)
    } else if let index = list.firstIndex(where: { ($0 as? NSObject) == (entry as? NSObject) }) {
      list.remove(at: index)
    }
    hooks[event] = list
    expected["hooks"] = hooks
    guard after == expected as NSDictionary else { throw Refusal.otherShape }
  }
}
