import CommunicationLineSetup
import Foundation
import Testing

/// A complete answers document; each test changes one thing in it.
enum AnswersText {
  static func agent(_ name: String, _ extra: String = "") -> String {
    #"{"name":""# + name + #"","client":"claude-code","folder":"/tmp/p""# + extra + "}"
  }

  static func full(
    channel: String = "commline", agents: String = agent("writer") + "," + agent("reader"),
    rest: String = ""
  ) -> String {
    #"{"version":1,"channel":""# + channel + #"","groups":[{"name":"demo","agents":["# + agents
      + #"]},{"name":"other","agents":["# + agent("far") + "]}]" + rest + "}"
  }

  static func parse(_ text: String) throws -> SetupAnswers {
    try SetupAnswers.parse(Data(text.utf8))
  }
}

struct SetupAnswersTests {
  @Test func test_aCompleteDocument_isRead() throws {
    let rest =
      #","reads":[{"reader":"writer","agent":"reader"},{"reader":"far","group":"demo"}],"#
      + #""sends_across":[{"from_group":"demo","to_group":"other"}],"#
      + #""mailboxes":[{"path":"/tmp/m.md","group":"demo","use":"register","#
      + #""roles":{"writer":"W","reader":"R"}}],"mailbox_folder":"/tmp/boxes","round_trip":true"#

    let answers = try AnswersText.parse(AnswersText.full(rest: rest))

    #expect(answers.channel == .commline, "the channel of new agents")
    #expect(answers.groups.map(\.name) == ["demo", "other"], "in the order given")
    #expect(answers.groups.first?.agents.first?.client == .claudeCode, "the client")
    #expect(
      answers.reads == [
        SetupAnswers.Read(reader: "writer", target: .agent("reader")),
        SetupAnswers.Read(reader: "far", target: .group("demo")),
      ], "who reads whom")
    #expect(answers.sendsAcross.map(\.toGroup) == ["other"], "who writes across")
    #expect(answers.mailboxes.first?.use == .register, "the mailbox")
    #expect(answers.roundTrip, "asked for")
  }

  @Test func test_withNothingExtra_nobodyReadsAnybody() throws {
    let answers = try AnswersText.parse(AnswersText.full())

    #expect(answers.reads.isEmpty && answers.sendsAcross.isEmpty, "the default is no right")
    #expect(answers.mailboxes.isEmpty && !answers.roundTrip, "and nothing else")
  }

  @Test(arguments: [
    ("not json", AnswersRefusal.Code.invalid),
    (#"{"version":2,"channel":"file","groups":[]}"#, .invalid),
    (#"{"version":1,"channel":"file","groups":[]}"#, .invalid),
    (AnswersText.full(rest: #","extra":1"#), .unknownField),
    (AnswersText.full(rest: #","round_trip":1"#), .invalid),
    (AnswersText.full(rest: #","channel":"file""#), .invalid),
    (AnswersText.full(agents: AnswersText.agent("a", #","label":"x","label":"y""#)), .invalid),
    (AnswersText.full(agents: AnswersText.agent(".hidden")), .nameRefused),
    (AnswersText.full(agents: AnswersText.agent("a b")), .nameRefused),
    (AnswersText.full(agents: AnswersText.agent("a") + "," + AnswersText.agent("A")), .nameRefused),
    (AnswersText.full(agents: AnswersText.agent("far")), .nameRefused),
    (AnswersText.full(agents: AnswersText.agent("a", #","label":"x->y""#)), .labelRefused),
    (AnswersText.full(rest: #","reads":[{"reader":"nobody","group":"demo"}]"#), .unknownReference),
    (AnswersText.full(rest: #","reads":[{"reader":"far","agent":"nobody"}]"#), .unknownReference),
    (AnswersText.full(rest: #","reads":[{"reader":"far"}]"#), .invalid),
    (
      AnswersText.full(rest: #","sends_across":[{"from_group":"demo","to_group":"none"}]"#),
      .unknownReference
    ),
    (
      AnswersText.full(channel: "file", rest: #","reads":[{"reader":"far","group":"demo"}]"#),
      .channelMixed
    ),
    (
      AnswersText.full(
        rest: #","mailboxes":[{"path":"/tmp/m.md","group":"demo","use":"register","#
          + #""roles":{"writer":"W","reader":"W"}}]"#), .cursorShared
    ),
    (
      AnswersText.full(
        rest: #","mailboxes":[{"path":"/tmp/m.md","group":"demo","use":"register","#
          + #""roles":{"far":"F"}}]"#), .unknownReference
    ),
  ])
  func test_whatIsWrong_isRefusedWithItsCode(text: String, code: AnswersRefusal.Code) {
    let refusal = #expect(throws: AnswersRefusal.self) { try AnswersText.parse(text) }

    #expect(refusal?.code == code, "\(text) gave \(String(describing: refusal))")
    #expect(refusal?.field.isEmpty == false, "the field is named")
  }
}
