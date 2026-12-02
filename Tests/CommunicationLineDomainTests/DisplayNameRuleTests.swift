import CommunicationLineDomain
import Testing

/// The one rule for the family and the display name of a principal: they end up in files and in
/// instructions that agents read.
@Suite struct DisplayNameRuleTests {
  @Test(arguments: ["ops", "alpha head", "Ünïcode", "a-b_c.d", "it's"])
  func test_accepted_plainText_isAccepted(text: String) {
    #expect(DisplayNameRule.isAccepted(text), "\(text) is plain text")
  }

  @Test(arguments: ["a`b", "`", "a\nb", "a\tb", "a\u{0}b", "a\u{1B}b", "a\u{7F}b", "a\u{85}b"])
  func test_accepted_backtickOrControlCharacter_isRefused(text: String) {
    #expect(!DisplayNameRule.isAccepted(text), "\(text.debugDescription) is refused")
  }

  @Test func test_description_namesTheRule() {
    #expect(
      DisplayNameRule.description == "must not contain control characters or backticks",
      "the sentence the service and the command line share")
  }
}
