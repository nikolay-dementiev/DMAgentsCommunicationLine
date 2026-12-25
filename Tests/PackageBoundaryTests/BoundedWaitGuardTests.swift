import Foundation
import Testing

/// A test that expects something to happen must not give it a number of seconds: on a slow machine
/// the thing happens later, and the test fails for a reason that has nothing to do with the code.
/// Such a wait takes `hangGuard`, or awaits the event itself. A number stays only where the test
/// expects that nothing happens, or holds something until it releases it.
struct BoundedWaitGuardTests {
  /// Single lines that may bound a wait with a number, by file, with the reason.
  static let lineAllowList: [String: [String: String]] = [
    "Sources/AgentMailTestSupport/CommlineTestService.swift": [
      "if !waitForExit(process, seconds: 3) {": "a slow exit is answered by SIGKILL, not a failure"
    ],
    "Tests/CommunicationLineStoreTests/InboxQuotaTests.swift": [
      "let early = second.finished.wait(timeout: .now() + 0.4) == .success":
        "expects that nothing happens"
    ],
    "Tests/CommunicationLineStoreTests/MessageConcurrencyTests.swift": [
      "let early = reading.wait(timeout: .now() + 0.3) == .success": "expects that nothing happens"
    ],
    "Tests/CommunicationLineInstallTests/ManifestLockTests.swift": [
      "let secondReadEarly = await signalled(secondHasRead, within: 0.4)":
        "expects that nothing happens"
    ],
    "Tests/CommunicationLineServiceTests/ParkedWaitSignalTests.swift": [
      "let none = await offPool { host.waitForParkedWaits(1, upTo: 0.01) }":
        "expects that nothing happens"
    ],
    "Tests/CommunicationLineServiceTests/ClosedConnectionSignalTests.swift": [
      "let never = await offPool { host.waitForClosedConnections(before + 2, upTo: 0.01) }":
        "expects that nothing happens"
    ],
    "Tests/CommunicationLineStoreTests/ParkedWaiterSignalTests.swift": [
      "let parked = await offPool { arrival.waitForPark(upTo: 0.01) { $0 >= 1 } }":
        "expects that nothing happens"
    ],
    "Tests/AgentMailAdaptersTests/HardDeadlineExpiryTests.swift": [
      "fallback: .milliseconds(100), kill: { _ = release.wait(timeout: .now() + 3600) },":
        "holds the kill until the test releases it"
    ],
    "Tests/CommunicationLineServiceTests/DeadlineIndependenceTests.swift": [
      "DispatchQueue.global().async { [release] in _ = release.wait(timeout: .now() + 3600) }":
        "holds a queue thread until the test releases it"
    ],
  ]

  private static let forms: [(name: String, pattern: String)] = [
    ("a wait of a number of seconds", #"timeout: *\.now\(\) *\+ *[0-9]"#),
    ("a wait helper given a number", #"(signalled|waitFor\w*)\(.*(within|upTo|seconds): *[0-9]"#),
    ("a polling deadline of a number", #"deadline *= *Date\(\)\.addingTimeInterval\( *[0-9]"#),
    (
      "an event awaited within a number",
      #"(within:|limit: Duration =) *\.(milli)?seconds\( *[0-9]"#
    ),
    (
      "a wait helper that defaults to a number",
      #"(func (signalled|waitFor\w*|outcomeOnExit|finish|printed)\().*(Double|TimeInterval) = [0-9]"#
    ),
    ("a time limit a slow machine can reach", #"\.timeLimit\(\.minutes\( *[1-9] *\)\)"#),
  ]

  /// The bounded waits on the lines of `text`, as "line N: name". Comment lines are skipped.
  static func hits(in text: String) -> [String] {
    var found: [String] = []
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    for (index, line) in lines.enumerated() where !line.drop(while: { $0 == " " }).hasPrefix("//") {
      for form in forms where line.range(of: form.pattern, options: .regularExpression) != nil {
        found.append("line \(index + 1): \(form.name)")
      }
    }
    return found
  }

  private static func packageRoot() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  @Test func test_noTestTarget_givesAnExpectedEventANumberOfSeconds() throws {
    let found = try BlockingPrimitiveGuardTests.violations(
      root: Self.packageRoot(),
      allowList: [
        "Tests/PackageBoundaryTests/BoundedWaitGuardTests.swift": "this guard",
        "Tests/PackageBoundaryTests/BlockingPrimitiveGuardTests.swift":
          "the other guard quotes them",
      ],
      lines: Self.lineAllowList, hits: Self.hits)
    #expect(found == [], "waits that a slow machine can lose: \(found)")
  }

  @Test func test_everyAllowedLine_exists() throws {
    for (path, lines) in Self.lineAllowList {
      let text = try String(
        contentsOf: Self.packageRoot().appendingPathComponent(path), encoding: .utf8)
      let present = Set(text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
      for line in lines.keys {
        #expect(present.contains(line), "\(path) no longer has the allowed line: \(line)")
      }
    }
  }

  @Test(arguments: [
    "done.wait(timeout: .now() + 20)", "await signalled(changes.entered, within: 60)",
    "await follower.waitForExit(seconds: 30)", "host.waitForParkedWaits(1, upTo: 5)",
    "let deadline = Date().addingTimeInterval(60)",
    "#expect(await exited(service, within: .seconds(5)))",
    "private func waitForLines(_ child: Child, seconds: Double = 60) async {",
    "@Test(.timeLimit(.minutes(1)))",
  ])
  func test_aBoundedWait_isFound(line: String) {
    #expect(Self.hits(in: line).count == 1, "\(line) is reported")
  }

  @Test(arguments: [
    "done.wait(timeout: .now() + hangGuard)", "await follower.waitForExit(seconds: hangGuard)",
    "let chunk = try? client.read(upTo: 65536)", "@Test(.timeLimit(.minutes(10)))",
    "fixture.advance(seconds: 3600)", "// done.wait(timeout: .now() + 20)",
  ])
  func test_aLineThatCannotBeLost_isNotFound(line: String) {
    #expect(Self.hits(in: line) == [], "\(line) is allowed")
  }
}
