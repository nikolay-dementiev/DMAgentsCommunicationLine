import CommunicationLineCLI
import CommunicationLineWire
import Foundation
import Testing

struct WaiterTests {
  private typealias Step = Result<WireResponse, any Error>

  private static let mail = Step.success(.success(.object(["outcome": .string("mail")])))
  private static let timeout = Step.success(.success(.object(["outcome": .string("timeout")])))
  private static let down = Step.failure(ServiceConnectionError.unreachable("no socket"))
  private static let garbled = Step.failure(ServiceConnectionError.invalidResponse)

  /// Runs `commline wait --until-mail` against a service that answers from `script`, one step per
  /// request. Past the end of the script the test fails instead of looping forever.
  private func waiter(
    _ script: [Step], extra: [String] = [], missing: Set<String> = [],
    secondsPerReading: TimeInterval = 0
  ) -> (status: Int32, harness: CLIHarness, requests: () -> Int) {
    let file = TokenFileFixture()
    defer { file.remove() }
    let queue = ScriptQueue(script)
    let harness = CLIHarness(answer: { _ in try queue.next().get() })
    harness.missingFolders = missing
    harness.secondsPerReading = secondsPerReading
    let status = harness.run(
      ["--store", "/tmp/cl-store", "--token-file", file.path, "wait", "--until-mail"] + extra)
    return (status, harness, { queue.taken })
  }

  @Test func test_untilMail_exitsZeroPrintingMail_whenMailIsWaiting() {
    let outcome = waiter([Self.mail])

    #expect(outcome.status == 0, "mail ends the wait")
    #expect(outcome.harness.standardOutput == "mail\n", "and says so")
  }

  @Test func test_untilMail_json_printsTheWaitDocumentOfTheService() {
    let document = Step.success(
      .success(.object(["outcome": .string("mail"), "version": .integer(1)])))

    let outcome = waiter([Self.timeout, document], extra: ["--json"])

    #expect(outcome.status == 0, "mail ends the wait")
    #expect(
      outcome.harness.standardOutput == "{\"outcome\":\"mail\",\"version\":1}\n",
      "the document of the service, once, and no timeout document on the way")
    #expect(outcome.harness.standardError.isEmpty, "nothing is said on standard error")
  }

  @Test func test_untilMail_json_aDocumentThatCannotBeEncoded_isOneErrorDocument() {
    let file = TokenFileFixture()
    defer { file.remove() }
    let harness = CLIHarness(
      encode: { _ in throw CocoaError(.coderInvalidValue) },
      answer: { _ in .success(.object(["outcome": .string("mail")])) })

    let status = harness.run(
      ["--store", "/tmp/cl-store", "--token-file", file.path, "wait", "--until-mail", "--json"])

    #expect(status == CommandExitStatus.failure.rawValue, "the wait failed")
    #expect(harness.standardOutput.isEmpty, "nothing on standard output")
    #expect(
      harness.standardError.contains("\"code\":\"commline_failed\""), "one error document")
  }

  @Test func test_untilMail_doesNotStopAtTheEndOfATimeoutCycle() {
    let outcome = waiter([Self.timeout, Self.timeout, Self.timeout, Self.mail])

    #expect(outcome.status == 0, "it kept waiting until mail came")
    #expect(outcome.requests() == 4, "one wait request per cycle")
    #expect(outcome.harness.standardOutput == "mail\n", "no timeout line is printed on the way")
    #expect(
      outcome.harness.connection.requests.allSatisfy {
        $0.operation == "wait" && $0.arguments.isEmpty
      }, "every cycle uses the service's own wait time")
  }

  @Test func test_untilMail_aSocketPathThatIsTooLong_isFinalAndNotRetried() {
    let outcome = waiter([.failure(ServiceConnectionError.pathTooLong("/long")), Self.mail])

    #expect(outcome.status == CommandExitStatus.failure.rawValue, "it ends with an error")
    #expect(outcome.requests() == 1, "it asked once and did not try again")
    #expect(outcome.harness.pauses.isEmpty, "and did not pause to try again")
  }

  @Test func test_untilMail_aTimeoutThatCameBackAtOnce_isFollowedByAPause() {
    let outcome = waiter([Self.timeout, Self.timeout, Self.mail])

    #expect(outcome.status == 0, "it still ends with mail")
    #expect(outcome.harness.pauses == [1, 1], "one second after each instant timeout")
  }

  @Test func test_untilMail_aTimeoutAfterARealWait_needsNoPause() {
    let outcome = waiter([Self.timeout, Self.timeout, Self.mail], secondsPerReading: 15)

    #expect(outcome.status == 0, "it ends with mail")
    #expect(outcome.harness.pauses.isEmpty, "a wait that lasted is followed at once by the next")
  }

  @Test func test_untilMail_survivesAServiceRestart() {
    let outcome = waiter(
      [Self.timeout, Self.down, Self.garbled, Self.down, Self.mail], secondsPerReading: 15)

    #expect(outcome.status == 0, "after the restart the waiter woke up with the mail")
    #expect(outcome.requests() == 5, "it reconnected for every attempt")
    #expect(outcome.harness.pauses.count == 3, "it paused before each reconnect")
    #expect(outcome.harness.pauses.allSatisfy { $0 > 0 }, "and never spun")
  }

  @Test func test_untilMail_aRefusedToken_endsItAtOnceWithTheAuthenticationStatus() {
    let refused = Step.success(.failure(code: .tokenRevoked, message: "the token was revoked"))

    let outcome = waiter([refused])

    #expect(outcome.status == CommandExitStatus.authentication.rawValue, "refused token")
    #expect(outcome.requests() == 1, "it does not retry a refusal")
    #expect(outcome.harness.standardError.contains("token_revoked"), "the reason is shown")
  }

  @Test func test_untilMail_whenTheStoreIsGone_saysNotInstalledInsteadOfWaitingForever() {
    let outcome = waiter([Self.down, Self.down, Self.down], missing: ["/tmp/cl-store"])

    #expect(outcome.status == CommandExitStatus.notInstalled.rawValue, "its own status")
    #expect(outcome.requests() == 1, "it looked once and gave up")
    #expect(outcome.harness.standardError.contains("/tmp/cl-store"), "it names the folder")
  }

  // MARK: - The bound on answers that are not mail

  private static let odd = Step.success(.success(.object(["outcome": .string("sideways")])))

  private static func bad(_ count: Int, _ step: Step = odd) -> [Step] {
    Array(repeating: step, count: count)
  }

  @Test func test_untilMail_theTenthAnswerInARowThatIsNotMailOrATimeout_endsTheWait() {
    let outcome = waiter(Self.bad(12))

    #expect(outcome.status == CommandExitStatus.protocolError.rawValue, "exit 8")
    #expect(outcome.requests() == 10, "it asked ten times and stopped")
    #expect(outcome.harness.standardOutput.isEmpty, "nothing on standard output")
    #expect(
      outcome.harness.standardError.hasPrefix(
        "commline: the service answered 10 times in a row with something that is not mail "
          + "or a timeout; the last answer was: "),
      "one line that says what happened")
    #expect(
      outcome.harness.standardError.filter { $0 == "\n" }.count == 1, "and it is one line")
  }

  @Test func test_untilMail_theLastAnswerInTheBoundMessage_isShortAndOnOneLine() {
    let long = String(repeating: "x\n", count: 500)
    let step = Step.success(.success(.object(["outcome": .string(long)])))

    let outcome = waiter(Self.bad(10, step))

    #expect(outcome.status == CommandExitStatus.protocolError.rawValue, "exit 8")
    #expect(outcome.harness.standardError.count < 400, "the answer is cut")
    #expect(
      outcome.harness.standardError.filter { $0 == "\n" }.count == 1,
      "and a line break in the answer does not make a second line")
  }

  @Test func test_untilMail_json_theBoundIsOneErrorDocument() {
    let outcome = waiter(Self.bad(10), extra: ["--json"])

    #expect(outcome.status == CommandExitStatus.protocolError.rawValue, "exit 8")
    #expect(outcome.harness.standardOutput.isEmpty, "nothing on standard output")
    #expect(
      outcome.harness.standardError.contains("\"code\":\"invalid_response\""),
      "the code of the document")
    #expect(
      outcome.harness.standardError.filter { $0 == "\n" }.count == 1, "exactly one document")
  }

  @Test func test_untilMail_nineBadAnswersThenMail_stillWaits() {
    let outcome = waiter(Self.bad(9) + [Self.mail])

    #expect(outcome.status == 0, "one short of the bound the wait goes on")
    #expect(outcome.requests() == 10, "mail came on the tenth request")
  }

  @Test func test_untilMail_aTimeoutBetweenBadAnswers_startsTheCountAgain() {
    let outcome = waiter(Self.bad(9) + [Self.timeout] + Self.bad(9) + [Self.mail])

    #expect(outcome.status == 0, "the count began again after the timeout")
    #expect(outcome.requests() == 20, "every request was answered")
  }

  @Test func test_untilMail_anUnreachableServiceBetweenBadAnswers_startsTheCountAgain() {
    let outcome = waiter(Self.bad(9) + [Self.down] + Self.bad(9) + [Self.mail])

    #expect(outcome.status == 0, "the count began again after the restart")
    #expect(outcome.requests() == 20, "every request was answered")
  }

  @Test func test_untilMail_unreadableAndOddAnswersCountTogether() {
    let outcome = waiter(Self.bad(5) + Self.bad(5, Self.garbled) + [Self.mail])

    #expect(outcome.status == CommandExitStatus.protocolError.rawValue, "exit 8")
    #expect(outcome.requests() == 10, "the tenth, of either kind, ended it")
  }

  @Test func test_untilMail_takesNoTimeout() {
    let outcome = waiter([Self.mail], extra: ["--timeout", "5"])

    #expect(outcome.status == CommandExitStatus.usage.rawValue, "the waiter has no time limit")
    #expect(outcome.requests() == 0, "nothing was sent")
  }
}

/// Hands out scripted steps and counts them.
private final class ScriptQueue: @unchecked Sendable {
  private let lock = NSLock()
  private var steps: [Result<WireResponse, any Error>]
  private(set) var taken = 0

  init(_ steps: [Result<WireResponse, any Error>]) { self.steps = steps }

  func next() -> Result<WireResponse, any Error> {
    lock.withLock {
      taken += 1
      guard !steps.isEmpty else {
        return .success(.failure(code: .internal, message: "the script ran out"))
      }
      return steps.removeFirst()
    }
  }
}
