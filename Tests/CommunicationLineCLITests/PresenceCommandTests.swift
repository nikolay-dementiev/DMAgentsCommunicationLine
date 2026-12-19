import CommunicationLineCLI
import CommunicationLineWire
import Foundation
import Testing

struct PresenceCommandTests {
  private let store = ["--store", "/tmp/cl-store"]
  private let report = [
    "presence", "report", "--client", "some-client", "--coverage", "turn_end", "--session-id",
    "s1", "--state", "open", "--turn", "busy",
  ]

  private func run(_ arguments: [String]) -> (status: Int32, harness: CLIHarness) {
    let file = TokenFileFixture()
    defer { file.remove() }
    let harness = CLIHarness(answer: { _ in .success(.object([:])) })
    let status = harness.run(store + ["--token-file", file.path] + arguments)
    return (status, harness)
  }

  @Test func test_presenceReport_carriesEveryFieldAndNoPrincipal() throws {
    let (status, harness) = run(report + ["--client-pid", "4321"])

    #expect(status == 0, "\(harness.standardError)")
    let request = try #require(harness.connection.requests.first)
    #expect(request.operation == "presence.report", "operation")
    #expect(
      request.arguments == [
        "client": .string("some-client"), "coverage": .string("turn_end"),
        "session_id": .string("s1"), "state": .string("open"), "turn": .string("busy"),
        "client_pid": .integer(4321),
      ], "no principal: the token names it")
    #expect(harness.standardOutput == "ok\n", "as acknowledge prints")
  }

  @Test func test_presenceReport_leavesOutWhatWasNotGiven() throws {
    let (status, harness) = run(report)

    #expect(status == 0, "\(harness.standardError)")
    let arguments = try #require(harness.connection.requests.first?.arguments)
    #expect(arguments["client_pid"] == nil, "no process id")
  }

  @Test func test_presenceReport_hasNoFlagToAskForANotification() {
    let (status, harness) = run(report + ["--notify"])

    #expect(status != 0, "--notify is not a flag of presence report")
    #expect(harness.connection.requests.isEmpty, "nothing was sent")
  }

  @Test(arguments: [
    ["presence", "report", "--client", "c"],
    [
      "presence", "report", "--client", "c", "--coverage", "none", "--session-id", "s",
      "--state", "open", "--turn", "idle", "--client-pid", "x",
    ],
  ])
  func test_presenceReport_withoutItsFields_isAUsageError(_ arguments: [String]) {
    let (status, harness) = run(arguments)

    #expect(status == CommandExitStatus.usage.rawValue, "\(arguments)")
    #expect(harness.connection.requests.isEmpty, "nothing sent")
  }

  @Test func test_waitWatchUntilMail_asksForAWatchEveryTime() {
    let file = TokenFileFixture()
    defer { file.remove() }
    let outcomes = Outcomes(["timeout", "mail"])
    let harness = CLIHarness(answer: { _ in
      .success(.object(["outcome": .string(outcomes.next()), "version": .integer(1)]))
    })

    let status = harness.run(
      store + ["--token-file", file.path, "wait", "--watch", "--until-mail"])

    #expect(status == 0, "\(harness.standardError)")
    #expect(
      harness.connection.requests.map { $0.arguments["watch"] } == [.bool(true), .bool(true)],
      "a later cycle must not turn the watch into listening")
  }

  @Test func test_waitWatch_asksForAWatch() throws {
    let (_, harness) = run(["wait", "--watch", "--timeout", "5"])

    #expect(
      harness.connection.requests.first?.arguments == [
        "watch": .bool(true), "timeout": .integer(5),
      ])
  }
}

private final class Outcomes: @unchecked Sendable {
  private let lock = NSLock()
  private var left: [String]

  init(_ outcomes: [String]) { left = outcomes }

  func next() -> String { lock.withLock { left.isEmpty ? "mail" : left.removeFirst() } }
}
