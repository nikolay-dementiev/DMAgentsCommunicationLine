/// The one rule for the family and the display name of a principal. Both end up in files and in
/// instructions that agents read, so a control or invisible formatting character or a backtick is refused wherever a name
/// enters: the service, the command line and the plan file of `family migrate` all use this.
public enum DisplayNameRule {
  /// The rule as a sentence, for a message that says what was refused.
  public static let description =
    "must not contain control, format or line separator characters, or backticks"

  /// Controls, format characters (bidirectional controls, zero-width characters) and the line and
  /// paragraph separators: none of them shows, and all of them change how a name reads.
  private static let refused: Set<Unicode.GeneralCategory> = [
    .control, .format, .lineSeparator, .paragraphSeparator,
  ]

  public static func isAccepted(_ text: String) -> Bool {
    !text.contains("`")
      && !text.unicodeScalars.contains { refused.contains($0.properties.generalCategory) }
  }
}
