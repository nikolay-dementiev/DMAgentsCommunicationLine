/// The one rule for the family, the display name and the role label of a principal. They end up in
/// files and in instructions that agents read, so a character that hides or changes what is read is
/// refused wherever a name enters: the service, the command line and the plan file of
/// `family migrate` all use this.
public enum DisplayNameRule {
  /// The rule as a sentence, for a message that says what was refused.
  public static let description =
    "must not contain control, format or line separator characters, backticks, @ or $"

  /// Controls, format characters (bidirectional controls, zero-width characters) and the line and
  /// paragraph separators: none of them shows, and all of them change how a name reads.
  private static let refusedCategories: Set<Unicode.GeneralCategory> = [
    .control, .format, .lineSeparator, .paragraphSeparator,
  ]

  /// A backtick ends a quoted command; a client may read `@` as a file to include and `$` as a
  /// variable.
  private static let refusedCharacters: Set<Unicode.Scalar> = ["`", "@", "$"]

  public static func isAccepted(_ text: String) -> Bool { firstRefused(in: text) == nil }

  /// The first character of `text` the rule refuses, written so that a reader can see it: the
  /// character itself when it shows, its code point when it does not. Nil for an accepted text.
  public static func firstRefused(in text: String) -> String? {
    for scalar in text.unicodeScalars {
      if refusedCharacters.contains(scalar) { return String(scalar) }
      if refusedCategories.contains(scalar.properties.generalCategory) {
        let hex = String(scalar.value, radix: 16, uppercase: true)
        return "U+" + String(repeating: "0", count: max(0, 4 - hex.count)) + hex
      }
    }
    return nil
  }

  /// The whole sentence for a refused text: the rule and the character found.
  public static func refusal(found character: String) -> String {
    "\(description) (found \(character))"
  }
}
