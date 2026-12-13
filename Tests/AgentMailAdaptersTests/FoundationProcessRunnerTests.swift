import AgentMailTestSupport
import AgentMailAdapters
import AgentMailApplication
import Foundation
import Testing

@Suite(.timeLimit(.minutes(10))) struct FoundationProcessRunnerTests {
  private let runner = FoundationProcessRunner()

  private func sh(_ script: String, limit: Int = 1_048_576) -> ProcessSpec {
    ProcessSpec(
      executable: "/bin/sh", arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"],
      outputLimit: limit)
  }

  @Test func capturesStatusAndBothStreams() async throws {
    let r = try await runner.run(sh("echo out; echo err >&2; exit 7"), timeout: .seconds(hangGuard))
    #expect(r.status == 7, "exit status is returned")
    #expect(String(decoding: r.stdout, as: UTF8.self) == "out\n", "standard output")
    #expect(String(decoding: r.stderr, as: UTF8.self) == "err\n", "standard error")
    #expect(!r.timedOut && !r.truncated, "neither flag is set")
  }

  @Test func theEnvironmentIsExactlyTheOneGiven() async throws {
    let spec = ProcessSpec(
      executable: "/usr/bin/env", environment: ["ONLY": "this"])
    let r = try await runner.run(spec, timeout: .seconds(hangGuard))
    #expect(String(decoding: r.stdout, as: UTF8.self) == "ONLY=this\n", "nothing is inherited")
  }

  /// A grandchild that keeps the pipe open: what it would still write is not in the result.
  @Test func outputThatWasNotReadToItsEndIsMarkedCut() async throws {
    let r = try await runner.run(sh("sleep 3600 & echo $!"), timeout: .seconds(hangGuard))
    let grandchild = try #require(
      pid_t(String(decoding: r.stdout, as: UTF8.self).dropLast()), "what had arrived is kept")
    defer { kill(grandchild, SIGKILL) }
    #expect(r.truncated, "and the result says that it may be cut")
  }

  @Test func aHungChildIsStoppedAtTheDeadline() async throws {
    let started = ContinuousClock.now
    let r = try await runner.run(sh("sleep 3600"), timeout: .milliseconds(400))
    #expect(r.timedOut, "the deadline is reported")
    #expect(
      ContinuousClock.now - started < .seconds(hangGuard), "returns, not after the sleep of an hour"
    )
  }

  /// Runs `script`, which creates the file `marker` once it is under way, and cancels the run then.
  private func cancelledOnceRunning(_ script: (_ marker: String) -> String) async throws
    -> ProcessResult
  {
    let folder = TemporaryFolder()
    let marker = folder.file("started")
    let spec = sh(script(marker))
    let task = Task { try await runner.run(spec, timeout: .seconds(hangGuard)) }
    let running = await eventually { FileManager.default.fileExists(atPath: marker) }
    #expect(running, "the child is under way")
    task.cancel()
    return try await task.value
  }

  @Test func cancellingTheTaskStopsTheChildAtOnce() async throws {
    let result = try await cancelledOnceRunning { "touch '\($0)'; exec sleep 3600" }

    #expect(!result.timedOut, "a cancel ended it, not the deadline")
    #expect(!result.truncated, "the child is gone and its output was read to the end")
    #expect(result.status != 0, "the child did not finish its sleep: status \(result.status)")
  }

  /// A grandchild keeps the output open for a moment after the cancelled child is gone: the wait
  /// for its end must not be cut short by the cancel. The grandchild leaves when its parent has.
  @Test func aCancelDoesNotShortenTheWaitForTheEndOfTheOutput() async throws {
    let result = try await cancelledOnceRunning {
      """
      parent=$$
      (trap '' TERM; while kill -0 $parent 2>/dev/null; do sleep 0.01; done; sleep 0.1) &
      touch '\($0)'; exec sleep 3600
      """
    }

    #expect(!result.truncated, "read to the end")
  }

  @Test func aChildThatIgnoresTermIsKilled() async throws {
    let started = ContinuousClock.now
    let r = try await runner.run(sh("trap '' TERM; exec sleep 3600"), timeout: .milliseconds(300))
    #expect(r.timedOut, "timed out")
    #expect(ContinuousClock.now - started < .seconds(hangGuard), "SIGKILL follows SIGTERM")
  }

  @Test func outputBeyondTheLimitIsDroppedAndReported() async throws {
    let r = try await runner.run(
      sh("yes | head -c 200000", limit: 1000), timeout: .seconds(hangGuard))
    #expect(r.stdout.count == 1000, "kept exactly the limit")
    #expect(r.truncated, "truncation is reported")
  }

  @Test func aMissingExecutableThrows() async {
    await #expect(throws: (any Error).self) {
      _ = try await runner.run(ProcessSpec(executable: "/nonexistent/x"), timeout: .seconds(1))
    }
  }
}
