/// The name a sender gives a message and keeps for it, so that it can say later which message it
/// meant. It is unique per sender, never changes, and is stored in lower case.
public struct MailID: Hashable, Sendable {
  public let rawValue: String

  /// A Mail-Id a caller supplied: a UUID in the 8-4-4-4-12 form, any version, either case.
  /// Anything else, including surrounding whitespace, braces or extra characters, throws.
  public init(parsing text: String) throws {
    guard Self.isUUID(text) else { throw MessageError.invalidMailID }
    rawValue = text.lowercased()
  }

  /// The Mail-Id of a message sent without one: the id of the message itself, in lower case so
  /// that it cannot differ from the same text parsed from a caller.
  public init(assignedTo id: MessageID) {
    rawValue = id.rawValue.lowercased()
  }

  /// A Mail-Id read back from storage, which was valid when it was stored.
  public init(stored text: String) {
    rawValue = text
  }

  private static let hyphenPositions: Set<Int> = [8, 13, 18, 23]

  private static func isUUID(_ text: String) -> Bool {
    let bytes = Array(text.utf8)
    guard bytes.count == 36 else { return false }
    for (index, byte) in bytes.enumerated() {
      if hyphenPositions.contains(index) {
        guard byte == UInt8(ascii: "-") else { return false }
      } else {
        let isHex =
          (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
          || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
          || (UInt8(ascii: "A")...UInt8(ascii: "F")).contains(byte)
        guard isHex else { return false }
      }
    }
    return true
  }
}
