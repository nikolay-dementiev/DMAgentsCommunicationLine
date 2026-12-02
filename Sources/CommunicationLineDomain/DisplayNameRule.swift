/// The one rule for the family and the display name of a principal. Both end up in files and in
/// instructions that agents read, so a control character or a backtick is refused wherever a name
/// enters: the service, the command line and the plan file of `family migrate` all use this.
public enum DisplayNameRule {
  /// The rule as a sentence, for a message that says what was refused.
  public static let description = "must not contain control characters or backticks"

  public static func isAccepted(_ text: String) -> Bool {
    !text.contains("`")
      && !text.unicodeScalars.contains { $0.properties.generalCategory == .control }
  }
}
