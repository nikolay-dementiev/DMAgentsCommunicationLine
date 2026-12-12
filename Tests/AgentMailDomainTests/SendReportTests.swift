import AgentMailDomain
import Testing

private func result(
  _ channel: ChannelID, _ outcome: ChannelResult.Outcome, role: ChannelResult.Role = .route
) -> ChannelResult {
  ChannelResult(channel: channel, role: role, outcome: outcome)
}

@Suite struct SendReportTests {
  @Test func everyRouteChannelDeliveredIsOkAndExitsZero() {
    let report = SendReport(results: [result(.file, .delivered), result(.commline, .alreadyThere)])
    #expect(report.outcome == .delivered, "all route channels took it")
    #expect(report.exitStatus == .ok, "exit 0 only when every route channel took it")
  }

  @Test func oneRouteChannelFailedIsPartialAndExitsThree() {
    let report = SendReport(results: [
      result(.file, .delivered), result(.commline, .failed("down")),
    ])
    #expect(report.outcome == .partial, "delivered but not everywhere")
    #expect(report.exitStatus == .partial, "a silent exit 0 on partial delivery is the bug")
  }

  @Test func deliveryOnlyByFailoverIsPartial() {
    let report = SendReport(results: [
      result(.commline, .failed("down")), result(.file, .delivered, role: .failover),
    ])
    #expect(report.outcome == .partial, "the route failed, failover delivered")
    #expect(report.exitStatus == .partial, "reported with the partial status")
  }

  @Test func nothingDeliveredIsFailedAndExitsOne() {
    let report = SendReport(results: [
      result(.file, .failed("lock")), result(.commline, .skipped("no identity")),
    ])
    #expect(report.outcome == .failed, "no channel took it")
    #expect(report.exitStatus == .failed, "nothing delivered exits 1, not 3")
  }

  @Test func aSkippedRouteChannelIsNotDelivered() {
    let report = SendReport(results: [result(.file, .delivered), result(.commline, .skipped("x"))])
    #expect(report.outcome == .partial, "skipped counts as not delivered")
  }

  @Test func exitStatusValuesAreTheDocumentedOnes() {
    #expect(ExitStatus.ok.rawValue == 0, "ok")
    #expect(ExitStatus.failed.rawValue == 1, "failed")
    #expect(ExitStatus.usage.rawValue == 2, "usage")
    #expect(ExitStatus.partial.rawValue == 3, "partial")
    #expect(ExitStatus.degraded.rawValue == 4, "degraded")
    #expect(ExitStatus.channelFailure.rawValue == 5, "channel failure wake")
    #expect(ExitStatus.alreadyWaiting.rawValue == 6, "already waiting")
  }
}
