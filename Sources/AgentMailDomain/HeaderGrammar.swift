/// What may stand in a mailbox header `[FROM -> TO: TAG]`. A role or a tag with one of these would
/// be read back as something else, up to naming another recipient.
public enum HeaderGrammar {
  private static let reserved: Set<Character> = [":", "[", "]"]

  public static func isTag(_ text: String) -> Bool {
    !text.isEmpty && !text.contains { reserved.contains($0) || $0.isNewline }
  }

  /// A role also may not hold an arrow, which separates the sender from the recipient.
  public static func isRole(_ text: String) -> Bool {
    isTag(text) && !text.contains("->") && !text.contains("→")
  }

  public static let roleRule =
    "a role may not be empty or hold ':', '[', ']', an arrow or a line break"
  public static let tagRule = "a tag may not be empty or hold ':', '[', ']' or a line break"
}
