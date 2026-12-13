import CommunicationLineDomain
import Testing

/// The one rule for the family and the display name of a principal: they end up in files and in
/// instructions that agents read.
@Suite struct DisplayNameRuleTests {
  @Test(arguments: ["ops", "alpha head", "Ünïcode", "a-b_c.d", "it's"])
  func test_accepted_plainText_isAccepted(text: String) {
    #expect(DisplayNameRule.isAccepted(text), "\(text) is plain text")
  }

  /// A client can read these in an instruction or command file as a variable or a file to include.
  @Test(arguments: ["a@b", "@file", "@", "a$b", "$ARGUMENTS", "$1", "$"])
  func test_accepted_atOrDollar_isRefused(text: String) {
    #expect(!DisplayNameRule.isAccepted(text), "\(text) is refused")
  }

  @Test(arguments: ["a`b", "`", "a\nb", "a\tb", "a\u{0}b", "a\u{1B}b", "a\u{7F}b", "a\u{85}b"])
  func test_accepted_backtickOrControlCharacter_isRefused(text: String) {
    #expect(!DisplayNameRule.isAccepted(text), "\(text.debugDescription) is refused")
  }

  /// Format characters (bidirectional controls, zero-width characters) and line or paragraph
  /// separators change how a name reads without showing, so they are refused like controls.
  @Test(arguments: [
    "a\u{200B}b", "a\u{200E}b", "a\u{202E}b", "a\u{2066}b", "a\u{FEFF}b", "a\u{00AD}b",
    "a\u{2028}b", "a\u{2029}b",
  ])
  func test_accepted_formatOrSeparatorCharacter_isRefused(text: String) {
    #expect(!DisplayNameRule.isAccepted(text), "\(text.debugDescription) is refused")
  }

  @Test(arguments: [
    ("a@b", "@"), ("$x", "$"), ("a`b", "`"), ("a\u{1}b", "U+0001"), ("a\u{200B}b", "U+200B"),
    ("a$@", "$"),
  ])
  func test_firstRefused_namesTheCharacter(text: String, found: String) {
    #expect(DisplayNameRule.firstRefused(in: text) == found, "the first refused character")
  }

  @Test func test_firstRefused_isNilForPlainText() {
    #expect(DisplayNameRule.firstRefused(in: "alpha head") == nil)
  }

  @Test func test_description_namesTheRule() {
    #expect(
      DisplayNameRule.description
        == "must not contain control, format or line separator characters, backticks, @ or $",
      "the sentence the service and the command line share")
  }
}
