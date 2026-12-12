/// What may stand in a mailbox header `[FROM -> TO: TAG]`. A role or a tag with one of these would
/// be read back as something else, up to naming another recipient.
public enum HeaderGrammar {
  private static let reserved: Set<Unicode.Scalar> = [":", "[", "]"]

  public static func isTag(_ text: String) -> Bool {
    // Scalar by scalar: a reserved character with a combining mark is one `Character` that equals
    // none of them, and the scripts that match the bytes still see it.
    !text.isEmpty && staysApart(text)
      && !text.unicodeScalars.contains { reserved.contains($0) || Character($0).isNewline }
  }

  /// A role also may not hold an arrow, which separates the sender from the recipient.
  public static func isRole(_ text: String) -> Bool {
    let scalars = text.unicodeScalars
    return isTag(text) && !scalars.contains("→")
      && !zip(scalars, scalars.dropFirst()).contains { $0 == ("-", ">") }
  }

  /// False when the first or the last scalar would join the delimiter or space next to it, so
  /// that the header would not be read back.
  private static func staysApart(_ text: String) -> Bool {
    (" " + text).count == text.count + 1 && (text + ":").count == text.count + 1
  }

  public static let roleRule =
    "a role may not be empty or hold ':', '[', ']', an arrow or a line break, or begin or end "
    + "with a mark that joins its neighbour"
  public static let tagRule =
    "a tag may not be empty or hold ':', '[', ']' or a line break, or begin or end with a mark "
    + "that joins its neighbour"
}
