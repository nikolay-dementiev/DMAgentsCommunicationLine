import AgentMailApplication
import AgentMailWake
import AgentMailWakeState
import Foundation
import Testing

private final class SpyRunner: ProcessRunner, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [(ProcessSpec, Duration)] = []
  var result = ProcessResult(
    status: 0, stdout: Data(), stderr: Data(), timedOut: false, truncated: false)
  var specs: [(ProcessSpec, Duration)] { lock.withLock { recorded } }

  func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
    lock.withLock { recorded.append((spec, timeout)) }
    return result
  }
}

struct NotifierTests {
  @Test func test_theTextTravelsAsArgumentsAndNeverInsideTheScript() async throws {
    let runner = SpyRunner()
    let title = "Mail for \"x\"; do shell script \"touch /tmp/pwned\""
    let body = "`$(id)` and 'quotes' \\ backslash"

    let outcome = await OsascriptNotifier(runner: runner).show(title: title, body: body)

    let (spec, _) = try #require(runner.specs.first, "one program was run")
    #expect(outcome == .shown, "a zero status is a shown notification")
    #expect(spec.executable == "/usr/bin/osascript", "the system program by its full path")
    #expect(spec.arguments.last == body, "the body is the last argument")
    #expect(spec.arguments.dropLast().last == title, "the title is the one before")
    #expect(spec.arguments.contains("-l") && spec.arguments.contains("JavaScript"), "the language")
    let script = try #require(
      spec.arguments.drop(while: { $0 != "-e" }).dropFirst().first, "a script follows -e")
    #expect(!script.contains("pwned") && !script.contains("quotes"), "no text inside the script")
    #expect(spec.environment.isEmpty, "an empty environment")
  }

  @Test func test_theScriptCallsOnlyDisplayNotification() async throws {
    let runner = SpyRunner()

    _ = await OsascriptNotifier(runner: runner).show(title: "t", body: "b")

    let script = try #require(
      runner.specs.first?.0.arguments.drop(while: { $0 != "-e" }).dropFirst().first, "script")
    #expect(script.contains("displayNotification"), "it shows a notification")
    for word in ["doShellScript", "eval", "Function", "ObjC.import", "system", ".run("] {
      #expect(!script.contains(word), "the script has no \(word)")
    }
  }

  @Test func test_aTimeLimitIsSet() async throws {
    let runner = SpyRunner()

    _ = await OsascriptNotifier(runner: runner).show(title: "t", body: "b")

    #expect(runner.specs.first?.1 == WakeLimits.notifierTimeout, "five seconds")
  }

  @Test func test_aFailureIsAnOutcomeWithAFixedCategory() async throws {
    let runner = SpyRunner()
    runner.result = ProcessResult(
      status: 1, stdout: Data(), stderr: Data("secret title text".utf8), timedOut: false,
      truncated: false)
    let failed = await OsascriptNotifier(runner: runner).show(title: "secret title text", body: "b")
    runner.result = ProcessResult(
      status: 0, stdout: Data(), stderr: Data(), timedOut: true, truncated: false)
    let late = await OsascriptNotifier(runner: runner).show(title: "t", body: "b")

    #expect(failed == .failed(category: "notifier_failed"), "no text of the notice in the outcome")
    #expect(late == .failed(category: "notifier_timeout"), "a timeout is its own category")
  }
}
