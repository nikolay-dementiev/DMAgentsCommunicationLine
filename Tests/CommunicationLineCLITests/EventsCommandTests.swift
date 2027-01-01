import CommunicationLineCLI
import CommunicationLineWire
import Foundation
import Testing

/// `commline events`: the lines it prints, how it pages and follows, and how it ends.
struct EventsCommandTests {
  private typealias Step = Result<WireResponse, any Error>

  private static func event(_ position: Int64) -> WireValue {
    .object([
      "type": .string("message"), "position": .integer(position),
      "message": .object(["id": .string("m\(position)"), "subject": .string("s")]),
      "names": .object([:]),
    ])
  }

  private static func page(_ positions: [Int64], through: Int64, head: Int64) -> Step {
    .success(
      .success(
        .object([
          "version": .integer(1), "events": .array(positions.map(event)),
          "through": .integer(through), "head": .integer(head),
        ])))
  }

  private static let down = Step.failure(ServiceConnectionError.unreachable("no socket"))

  private func events(
    _ script: [Step], extra: [String] = ["--json"], secondsPerReading: TimeInterval = 0,
    closedAfter: Int? = nil
  ) -> (status: Int32, harness: CLIHarness, lines: [[String: Any]]) {
    let file = TokenFileFixture()
    defer { file.remove() }
    let queue = ScriptQueue(script)
    let harness = CLIHarness(answer: { _ in try queue.next().get() })
    harness.secondsPerReading = secondsPerReading
    harness.outputClosedAfterRequests = closedAfter
    let status = harness.run(
      ["--store", "/tmp/cl-store", "--token-file", file.path, "events"] + extra)
    let lines = harness.standardOutput.split(separator: "\n").compactMap { line in
      (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    }
    return (status, harness, lines)
  }

  private func types(_ lines: [[String: Any]]) -> [String] {
    lines.compactMap { $0["type"] as? String }
  }

  @Test func test_withoutJSON_isAUsageError_andAsksNothing() {
    let outcome = events([], extra: [])

    #expect(outcome.status == 2, "events prints JSON lines only")
    #expect(outcome.harness.connection.requests.isEmpty, "nothing was asked of the service")
    #expect(outcome.harness.standardError.contains("--json"), "the message names the option")
  }

  @Test func test_aHistory_printsEachEventAsOneLineWithItsVersion_thenCaughtUp() {
    let outcome = events([Self.page([1, 3], through: 3, head: 3)])

    #expect(outcome.status == 0, "the history is printed and the command ends")
    #expect(types(outcome.lines) == ["message", "message", "caught_up"], "events, then caught up")
    #expect(outcome.lines.map { $0["version"] as? Int } == [1, 1, 1], "every line has version 1")
    #expect(outcome.lines.map { $0["position"] as? Int } == [1, 3, 3], "with its position")
    #expect(
      (outcome.lines.first?["message"] as? [String: Any])?["id"] as? String == "m1",
      "the message of the event is kept")
    #expect(outcome.harness.standardError.isEmpty, "nothing is said on standard error")
  }

  @Test func test_anEmptyStore_printsOnlyCaughtUpAtZero() {
    let outcome = events([Self.page([], through: 0, head: 0)])

    #expect(types(outcome.lines) == ["caught_up"], "the history ends even when it is empty")
    #expect(outcome.lines.first?["position"] as? Int == 0, "at position zero")
  }

  @Test func test_after_isSentAsTheStartingPosition() {
    let outcome = events([Self.page([], through: 7, head: 7)], extra: ["--json", "--after", "7"])

    #expect(outcome.harness.connection.requests.first?.arguments["after"] == .integer(7), "sent")
    #expect(outcome.lines.first?["position"] as? Int == 7, "caught up at the position given")
    #expect(
      outcome.harness.connection.requests.first?.arguments["run"] == nil,
      "a history that does not follow asks for no run")
    #expect(
      outcome.harness.connection.requests.first?.arguments["wait"] == nil,
      "and does not ask to wait")
  }

  @Test func test_aPageThatDoesNotReachTheHead_isFollowedByTheNextAtOnce() {
    let outcome = events([
      Self.page([1], through: 1000, head: 1500), Self.page([1200], through: 1500, head: 1500),
    ])

    #expect(
      outcome.harness.connection.requests.map { $0.arguments["after"] }
        == [.integer(0), .integer(1000)], "the second request starts where the first looked to")
    #expect(
      types(outcome.lines) == ["message", "message", "caught_up"],
      "caught up is printed once, at the end of the history")
  }

  @Test func test_follow_asksWithOneRunAndAWait_andPrintsWhatComes() {
    let outcome = events(
      [
        Self.page([1], through: 1, head: 1), Self.page([2], through: 2, head: 2),
        Self.page([], through: 2, head: 2), Self.down,
      ], extra: ["--json", "--follow"])

    let requests = outcome.harness.connection.requests
    #expect(
      requests.first?.arguments["wait"] == nil,
      "the history is read without a wait, so caught up comes at once")
    #expect(
      requests.allSatisfy { $0.arguments["run"] == .string("run-under-test") },
      "every request names the one run, the first one too")
    #expect(
      requests.dropFirst().allSatisfy { $0.arguments["wait"] == .integer(10) },
      "and asks to wait")
    #expect(
      requests.map { $0.arguments["after"] } == [
        .integer(0), .integer(1), .integer(2), .integer(2),
      ],
      "each continues where the page before ended")
    #expect(
      types(outcome.lines) == ["message", "caught_up", "message"],
      "caught up once the history is done, then each new event")
  }

  @Test func test_follow_endsWith3AsSoonAsTheServiceIsGone_afterPrintingWhatItHas() {
    let outcome = events(
      [Self.page([1], through: 1, head: 1), Self.down], extra: ["--json", "--follow"])

    #expect(outcome.status == 3, "the service is not reachable")
    #expect(types(outcome.lines) == ["message", "caught_up"], "the lines before it stay")
    #expect(
      outcome.harness.standardError.contains("\"code\":\"service_unreachable\""),
      "the error document goes to standard error")
    #expect(outcome.harness.connection.requests.count == 2, "it did not try again")
  }

  @Test func test_follow_printsCaughtUpAgain_afterAQuietHalfMinute() {
    let quiet = events(
      [Self.page([], through: 0, head: 0), Self.page([], through: 0, head: 0), Self.down],
      extra: ["--json", "--follow"], secondsPerReading: 31)
    let busy = events(
      [Self.page([], through: 0, head: 0), Self.page([], through: 0, head: 0), Self.down],
      extra: ["--json", "--follow"], secondsPerReading: 0)

    #expect(types(quiet.lines) == ["caught_up", "caught_up"], "a silent stream says it is alive")
    #expect(types(busy.lines) == ["caught_up"], "a stream that was just heard from does not")
  }

  @Test func test_aFailureMidStream_isOneErrorDocumentAfterTheLines_withItsStatus() {
    let refused = Step.success(
      .failure(code: .positionUnknown, message: "position 9 is above the head"))
    let outcome = events([Self.page([1], through: 1000, head: 2000), refused])

    #expect(outcome.status == 7, "invalid input")
    #expect(types(outcome.lines) == ["message"], "the line of the first page was printed")
    #expect(
      outcome.harness.standardError.contains("\"code\":\"position_unknown\""),
      "the code is on standard error")
  }

  @Test func test_aPageThatMovesBackwards_isAnInvalidResponse() {
    let outcome = events([Self.page([], through: 3, head: 3)], extra: ["--json", "--after", "5"])

    #expect(outcome.status == 8, "protocol")
    #expect(outcome.lines.isEmpty, "nothing is printed from an answer that cannot be right")
  }

  @Test func test_aRunThatFailsInTheHistory_givesThePlaceBack() {
    let refused = Step.success(.failure(code: .positionUnknown, message: "no such position"))

    let outcome = events(
      [Self.page([1], through: 1, head: 2), refused], extra: ["--json", "--follow"])

    let requests = outcome.harness.connection.requests
    #expect(outcome.status == 7, "the failure is still what the command ends with")
    #expect(requests.count == 3, "the two reads and the request that ends the run")
    #expect(requests.last?.arguments["end"] == .bool(true), "the place does not wait out its lease")
    #expect(requests.last?.arguments["after"] == .integer(1), "from the position it had reached")
  }

  /// The service would refuse the end too, and the complaint would stand before the error.
  @Test func test_aRunWhoseTokenIsRefused_asksForNothingMore() {
    let refused = Step.success(.failure(code: .tokenRevoked, message: "the token was revoked"))

    let outcome = events(
      [Self.page([1], through: 1, head: 2), refused], extra: ["--json", "--follow"])

    #expect(outcome.harness.connection.requests.count == 2, "no request to end the run")
    #expect(
      outcome.harness.standardError.hasPrefix("{"),
      "the error document stands alone: \(outcome.harness.standardError)")
  }

  @Test func test_aRunEndedByAnAnswerItCannotUse_givesThePlaceBack() {
    let outcome = events(
      [Self.page([1], through: 1, head: 2), Self.page([], through: 0, head: 2)],
      extra: ["--json", "--follow"])

    let requests = outcome.harness.connection.requests
    #expect(outcome.status == 8, "protocol")
    #expect(requests.last?.arguments["end"] == .bool(true), "given back")
  }

  @Test func test_whenTheReaderOfStandardOutputIsGone_itGivesTheRunBackOnceAndAsksNoMore() {
    let outcome = events(
      [
        Self.page([1], through: 1, head: 1), Self.page([2], through: 2, head: 2),
        Self.page([], through: 2, head: 2),
      ], extra: ["--json", "--follow"], closedAfter: 2)

    let requests = outcome.harness.connection.requests
    #expect(outcome.status == 0, "a closed pipe is not a failure of the command")
    #expect(requests.count == 3, "two reads and then the one request that ends the run")
    #expect(requests.last?.arguments["end"] == .bool(true), "the last request ends the run")
    #expect(requests.last?.arguments["after"] == .integer(2), "from the position it had reached")
    #expect(
      requests.last?.arguments["run"] == requests[1].arguments["run"],
      "the run it ends is the run that was following")
    #expect(outcome.harness.standardError.isEmpty, "and nothing is said about it")
  }

  @Test func test_whenTheRunCannotBeGivenBack_theCommandStillEndsWell_andSaysSo() {
    let outcome = events(
      [Self.page([1], through: 1, head: 1), Self.page([2], through: 2, head: 2), Self.down],
      extra: ["--json", "--follow"], closedAfter: 2)

    #expect(outcome.status == 0, "the place frees itself after a minute, so it is not a failure")
    #expect(
      outcome.harness.standardError.contains("place"),
      "the failure is visible: \(outcome.harness.standardError)")
  }

  @Test func test_whenTheReaderIsGoneDuringTheHistory_thePlaceIsGivenBack() {
    let outcome = events(
      [Self.page([1], through: 1, head: 2), Self.page([2], through: 2, head: 2)],
      extra: ["--json", "--follow"], closedAfter: 1)

    let requests = outcome.harness.connection.requests
    #expect(outcome.status == 0, "a closed pipe ends the command")
    #expect(requests.count == 2, "one read and the request that ends the run")
    #expect(requests.last?.arguments["end"] == .bool(true), "the place was taken by the first")
    #expect(
      requests.last?.arguments["run"] == requests.first?.arguments["run"], "of that same run")
  }

  @Test func test_whenTheReaderIsGoneBeforeTheFirstRequest_nothingIsAsked() {
    let outcome = events(
      [Self.page([1], through: 1, head: 1)], extra: ["--json", "--follow"], closedAfter: 0)

    #expect(outcome.status == 0, "a closed pipe ends the command")
    #expect(outcome.harness.connection.requests.isEmpty, "no place was taken, none is given back")
  }

  @Test func test_aRunPastTheLimit_isRefusedBeforeItsFirstLine() {
    let refused = Step.success(.failure(code: .tooManyFollowers, message: "no place"))

    let outcome = events([refused], extra: ["--json", "--follow"])

    #expect(outcome.status == 8, "protocol")
    #expect(outcome.lines.isEmpty, "nothing says that the run follows")
    #expect(
      outcome.harness.connection.requests.map { $0.arguments["run"] } == [
        .string("run-under-test")
      ], "the one request asked for the place")
  }

  /// A service of 0.4.0 ignores the name of a run that does not wait, so it refuses a run past the
  /// limit only after the history.
  @Test func test_aServiceThatIgnoresTheFirstName_refusesAfterTheHistory() {
    let refused = Step.success(.failure(code: .tooManyFollowers, message: "no place"))

    let outcome = events(
      [Self.page([1], through: 1, head: 1), refused], extra: ["--json", "--follow"])

    #expect(outcome.status == 8, "protocol")
    #expect(types(outcome.lines) == ["message", "caught_up"], "the history came first")
  }

  @Test func test_follow_andAfter_canBeGivenTogether() {
    let outcome = events(
      [Self.page([], through: 4, head: 4), Self.down],
      extra: ["--json", "--follow", "--after", "4"])

    #expect(
      outcome.harness.connection.requests.first?.arguments["after"] == .integer(4), "from 4")
    #expect(outcome.status == 3, "and it follows until the service goes")
  }

  @Test func test_aPageThatStandsStillBeforeTheHead_isAnInvalidResponse_notALoop() {
    let stuck = Self.page([], through: 0, head: 5)

    let outcome = events([stuck, stuck, stuck])

    #expect(outcome.status == 8, "protocol")
    #expect(outcome.harness.connection.requests.count == 1, "it did not ask again")
  }

  @Test func test_follow_doesNotRepeatCaughtUp_afterAPageThatPrintedEvents() {
    let outcome = events(
      [
        Self.page([], through: 1, head: 1), Self.page([2], through: 2, head: 2), Self.down,
      ], extra: ["--json", "--follow"], secondsPerReading: 31)

    #expect(
      types(outcome.lines) == ["caught_up", "message"],
      "a line of any kind shows the stream is alive")
  }

  @Test func test_follow_countsTheQuietFromTheLastLine_notFromTheStart() {
    let empty = Self.page([], through: 1, head: 1)
    let still = Self.page([], through: 2, head: 2)
    let outcome = events(
      [empty, Self.page([2], through: 2, head: 2), still, still, Self.down],
      extra: ["--json", "--follow"], secondsPerReading: 10)

    #expect(
      types(outcome.lines) == ["caught_up", "message"],
      "twenty quiet seconds after the last line are not yet half a minute")
    #expect(outcome.status == 3, "the script ended at the service going away")
  }
}
