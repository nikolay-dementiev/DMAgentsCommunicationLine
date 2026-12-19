import AgentMailHook
import Testing

struct PresenceReportTests {
  private func arguments(
    _ moment: PresenceReport.Moment, pid: Int32? = 4242, client: ClientKind = .claudeCode
  ) -> [String]? {
    PresenceReport(moment: moment, client: client, sessionID: "s-1", clientPID: pid).arguments
  }

  private func shape(state: String, turn: String, pid: Bool) -> [String] {
    [
      "presence", "report", "--client", "claude-code", "--coverage", "turn_end", "--session-id",
      "s-1",
    ]
      + ["--state", state, "--turn", turn] + (pid ? ["--client-pid", "4242"] : [])
  }

  @Test func test_eachMoment_hasItsExactArgumentList() {
    #expect(arguments(.sessionStart) == shape(state: "open", turn: "idle", pid: true), "start")
    #expect(arguments(.prompt) == shape(state: "open", turn: "busy", pid: true), "prompt")
    #expect(arguments(.stopped) == shape(state: "open", turn: "idle", pid: true), "stop")
    #expect(
      arguments(.stoppedAndForcedATurn) == shape(state: "open", turn: "busy", pid: true),
      "stop that forces a turn")
    #expect(arguments(.sessionEnd) == shape(state: "ended", turn: "idle", pid: false), "end")
  }

  @Test func test_noReport_everyAsksToBeNotified() {
    let all: [PresenceReport.Moment] = [
      .sessionStart, .prompt, .stopped, .stoppedAndForcedATurn, .sessionEnd,
    ]
    for moment in all {
      #expect(arguments(moment)?.contains("--notify") == false, "\(moment) never passes --notify")
      #expect(
        arguments(moment)?.contains("turn_end") == true, "\(moment) says the coverage is turn_end")
    }
  }

  @Test func test_anOpenSessionWithoutAProcess_isNotReported() {
    #expect(
      PresenceReport(moment: .prompt, client: .codex, sessionID: "s-1", clientPID: nil).arguments
        == nil,
      "no identified client process, no open report")
  }
}
