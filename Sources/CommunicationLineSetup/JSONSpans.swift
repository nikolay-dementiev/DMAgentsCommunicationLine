import Foundation

/// Where each value of a strict JSON document begins and ends. The scan is a loop with its own
/// stack and a fixed depth, and it takes nothing a lenient parser would: no BOM, comment or
/// trailing comma, and no key twice.
struct JSONSpans {
  struct Item {
    /// Nil in an array.
    let key: String?
    /// Where the item begins: its key, or the value in an array.
    let start: Int
    let value: Int
  }

  struct Node {
    enum Kind { case object, array, scalar }
    let kind: Kind
    let start: Int
    var end = 0
    var items: [Item] = []
  }

  private(set) var nodes: [Node] = []
  var root: Node { nodes[0] }

  private static let depth = 64
  private static let limit = 1 << 20

  private let bytes: [UInt8]
  private var index = 0

  init(_ data: Data) throws {
    bytes = [UInt8](data)
    guard bytes.count <= Self.limit, !bytes.contains(0), !data.starts(with: [0xEF, 0xBB, 0xBF]),
      String(data: data, encoding: .utf8) != nil
    else { throw HookFile.Refusal.notJSON }
    try scan()
    space()
    guard index == bytes.count else { throw HookFile.Refusal.notJSON }
  }

  func child(_ key: String, of node: Node) -> Int? {
    node.items.first { $0.key == key }?.value
  }

  private mutating func scan() throws {
    var open: [(node: Int, keys: Set<String>)] = []
    var pending: (key: String?, start: Int)?
    while true {
      space()
      // The key, when the value to come is a member of an object.
      if let top = open.last, nodes[top.node].kind == .object, pending == nil {
        let start = index
        let key = try string()
        guard open[open.count - 1].keys.insert(key).inserted else {
          throw HookFile.Refusal.repeatedKey
        }
        space()
        try take(":")
        space()
        pending = (key, start)
      }
      let node = nodes.count
      if let top = open.last {
        nodes[top.node].items.append(
          .init(key: pending?.key, start: pending?.start ?? index, value: node))
      }
      pending = nil
      let start = index
      if peek("{") || peek("[") {
        guard open.count < Self.depth else { throw HookFile.Refusal.tooDeep }
        let kind: Node.Kind = peek("{") ? .object : .array
        nodes.append(Node(kind: kind, start: start))
        index += 1
        space()
        if !peek(kind == .object ? "}" : "]") {
          open.append((node, []))
          continue
        }
        index += 1
      } else {
        nodes.append(Node(kind: .scalar, start: start))
        try scalar()
      }
      nodes[node].end = index
      // Close every container that ends here, then go on after a comma.
      while let top = open.last {
        space()
        if peek(",") {
          index += 1
          break
        }
        try take(nodes[top.node].kind == .object ? "}" : "]")
        nodes[top.node].end = index
        open.removeLast()
      }
      if open.isEmpty { return }
    }
  }

  private func peek(_ character: Unicode.Scalar) -> Bool {
    index < bytes.count && bytes[index] == UInt8(ascii: character)
  }

  private mutating func take(_ character: Unicode.Scalar) throws {
    guard peek(character) else { throw HookFile.Refusal.notJSON }
    index += 1
  }

  private mutating func space() {
    while index < bytes.count, [9, 10, 13, 32].contains(bytes[index]) { index += 1 }
  }

  /// The string at the cursor, decoded.
  private mutating func string() throws -> String {
    let start = index
    try take("\"")
    while index < bytes.count, !peek("\"") {
      guard bytes[index] >= 0x20 else { throw HookFile.Refusal.notJSON }
      index += peek("\\") ? 2 : 1
    }
    try take("\"")
    guard let text = Self.value(Data(bytes[start..<index])) as? String else {
      throw HookFile.Refusal.notJSON
    }
    return text
  }

  private mutating func scalar() throws {
    if peek("\"") {
      _ = try string()
      return
    }
    let start = index
    while index < bytes.count, ![9, 10, 13, 32, 44, 93, 125].contains(bytes[index]) { index += 1 }
    let word = String(decoding: bytes[start..<index], as: UTF8.self)
    let number = #"^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$"#
    guard
      ["true", "false", "null"].contains(word)
        || word.range(of: number, options: .regularExpression) != nil
    else { throw HookFile.Refusal.notJSON }
  }

  /// The parsed value of one span.
  static func value(_ data: Data) -> Any? {
    do {
      return try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    } catch {
      return nil
    }
  }
}
