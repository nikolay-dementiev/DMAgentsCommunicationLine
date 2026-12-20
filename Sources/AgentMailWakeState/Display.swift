/// The one place a text from outside is made safe to show: an agent name, a family, a client or a
/// folder reaches a notification, a log line or `status` only through `safe`. Names of file
/// mailboxes and folder names are not checked by any service, so the same rule is applied to every
/// string that is inserted, whatever its source.
public enum Display {
  public static let nameLimit = 40
  public static let titleLimit = 80
  public static let bodyLimit = 200

  private static let refusedCategories: Set<Unicode.GeneralCategory> = [
    .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate,
  ]

  private static let marks: Set<Unicode.GeneralCategory> = [
    .nonspacingMark, .spacingMark, .enclosingMark,
  ]

  /// A backtick ends a quoted command; a client may read `@` as a file to include and `$` as a
  /// variable.
  private static let refusedCharacters: Set<Unicode.Scalar> = ["`", "@", "$"]

  /// `text` with every refused scalar replaced by `?`, each run of combining marks cut to one, and
  /// at most `limit` characters (grapheme clusters). A text that was cut ends in an ellipsis.
  public static func safe(_ text: String, limit: Int = nameLimit) -> String {
    var out = String.UnicodeScalarView()
    var previousWasMark = false
    var hasBase = false
    for scalar in text.unicodeScalars {
      let category = scalar.properties.generalCategory
      if refusedCharacters.contains(scalar) || refusedCategories.contains(category) {
        out.append("?")
        previousWasMark = false
        hasBase = true
      } else if marks.contains(category) {
        // A mark with no base to sit on, or a second mark in a row, shows nothing useful.
        if hasBase, !previousWasMark { out.append(scalar) }
        previousWasMark = true
      } else {
        out.append(category == .spaceSeparator ? " " : scalar)
        previousWasMark = false
        hasBase = true
      }
    }
    let clean = String(out)
    guard clean.count > limit else { return clean }
    return String(clean.prefix(limit)) + "…"
  }
}
