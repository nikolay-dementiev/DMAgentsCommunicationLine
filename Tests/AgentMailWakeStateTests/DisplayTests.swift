import AgentMailWakeState
import Testing

struct DisplayTests {
  @Test func test_anOrdinaryName_isUnchanged() {
    #expect(Display.safe("worker-1") == "worker-1", "a plain name")
    #expect(Display.safe("Gesundheit über alles") == "Gesundheit über alles", "letters and spaces")
  }

  @Test(arguments: [
    ("proj\u{202E}txt", "proj?txt", "a right-to-left override"),
    ("a\u{200D}b", "a?b", "a zero-width joiner"),
    ("line\none", "line?one", "a newline"),
    ("tab\there", "tab?here", "a tab"),
    ("a`b", "a?b", "a backtick"),
    ("a@b", "a?b", "an at sign"),
    ("a$b", "a?b", "a dollar sign"),
    ("a\u{E000}b", "a?b", "a private-use scalar"),
    ("a\u{0378}b", "a?b", "an unassigned scalar"),
    ("a\u{2028}b", "a?b", "a line separator"),
  ])
  func test_aRefusedScalar_isReplacedByAQuestionMark(
    _ input: String, _ expected: String, _ why: String
  ) {
    #expect(Display.safe(input) == expected, "\(why)")
  }

  @Test func test_aCombiningRun_isCollapsedToOneMark() {
    let stacked = "e" + String(repeating: "\u{0301}", count: 30)

    #expect(Display.safe(stacked).unicodeScalars.count <= 2, "a base and at most one mark")
  }

  @Test func test_aLongText_isCutAtTheLimitInCharacters_notBytes() {
    let long = String(repeating: "é", count: 100)
    let cut = Display.safe(long)

    #expect(cut.count == Display.nameLimit + 1, "the limit, then an ellipsis")
    #expect(cut.hasSuffix("…"), "the cut is visible")
  }

  @Test func test_aFamilyOfScalars_isNeverSplitByTheCut() {
    let family = String(repeating: "👨‍👩‍👧", count: 60)

    #expect(Display.safe(family).contains("?"), "the joiner is refused, so no cluster is kept")
  }

  @Test func test_aHostileTenKilobyteText_staysWithinTheTotalCap() {
    let text = Display.safe(String(repeating: "x", count: 10_000), limit: Display.bodyLimit)

    #expect(text.count == Display.bodyLimit + 1, "cut at the body limit")
  }

  @Test func test_aNameThatStartsWithADash_keepsItsText() {
    #expect(Display.safe("-e") == "-e", "the notifier puts a fixed prefix before it")
  }
}
