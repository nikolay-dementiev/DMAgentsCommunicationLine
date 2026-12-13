import AgentMailAdapters
import AgentMailApplication
import Foundation
import Testing

@Suite struct FoundationProcessRunnerTests {
  private let runner = FoundationProcessRunner()

  private func sh(_ script: String, limit: Int = 1_048_576) -> ProcessSpec {
    ProcessSpec(
      executable: "/bin/sh", arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"],
      outputLimit: limit)
  }

  @Test func capturesStatusAndBothStreams() async throws {
    let r = try await runner.run(sh("echo out; echo err >&2; exit 7"), timeout: .seconds(5))
    #expect(r.status == 7, "exit status is returned")
    #expect(String(decoding: r.stdout, as: UTF8.self) == "out\n", "standard output")
    #expect(String(decoding: r.stderr, as: UTF8.self) == "err\n", "standard error")
    #expect(!r.timedOut && !r.truncated, "neither flag is set")
  }

  @Test func theEnvironmentIsExactlyTheOneGiven() async throws {
    let spec = ProcessSpec(
      executable: "/usr/bin/env", environment: ["ONLY": "this"])
    let r = try await runner.run(spec, timeout: .seconds(5))
    #expect(String(decoding: r.stdout, as: UTF8.self) == "ONLY=this\n", "nothing is inherited")
  }

  /// A grandchild that keeps the pipe open: what it would still write is not in the result.
  @Test func outputThatWasNotReadToItsEndIsMarkedCut() async throws {
    let r = try await runner.run(sh("sleep 60 & echo $!"), timeout: .seconds(20))
    let grandchild = try #require(
      pid_t(String(decoding: r.stdout, as: UTF8.self).dropLast()), "what had arrived is kept")
    defer { kill(grandchild, SIGKILL) }
    #expect(r.truncated, "and the result says that it may be cut")
  }

  @Test func aHungChildIsStoppedAtTheDeadline() async throws {
    let started = ContinuousClock.now
    let r = try await runner.run(sh("sleep 120"), timeout: .milliseconds(400))
    #expect(r.timedOut, "the deadline is reported")
    #expect(ContinuousClock.now - started < .seconds(100), "returns promptly, not after 120 s")
  }

  @Test func cancellingTheTaskStopsTheChildAtOnce() async throws {
    let spec = sh("exec sleep 120")
    let task = Task { try await runner.run(spec, timeout: .seconds(60)) }
    try await Task.sleep(for: .milliseconds(300))
    let started = ContinuousClock.now
    task.cancel()
    let result = try await task.value
    #expect(
      ContinuousClock.now - started < .seconds(100),
      "returned promptly after cancel, not after 120 s")
    #expect(!result.timedOut, "a cancel is not a deadline")
    #expect(!result.truncated, "the child is gone and its output was read to the end")
    #expect(result.status != 0, "the child did not finish its sleep: status \(result.status)")
  }

  /// A grandchild keeps the output open for a moment after the cancelled child is gone: the wait
  /// for its end must not be cut short by the cancel.
  @Test func aCancelDoesNotShortenTheWaitForTheEndOfTheOutput() async throws {
    let task = Task {
      try await runner.run(
        sh("(trap '' TERM; exec sleep 0.3) & exec sleep 120"), timeout: .seconds(60))
    }
    try await Task.sleep(for: .milliseconds(50))
    task.cancel()
    let result = try await task.value
    #expect(!result.truncated, "read to the end")
  }

  @Test func aChildThatIgnoresTermIsKilled() async throws {
    let started = ContinuousClock.now
    let r = try await runner.run(sh("trap '' TERM; sleep 120"), timeout: .milliseconds(300))
    #expect(r.timedOut, "timed out")
    // The child would live 120 s: a result well before that proves the kill, and the margin
    // absorbs the time a starved concurrency pool needs to resume this test.
    #expect(
      ContinuousClock.now - started < .seconds(100), "SIGKILL follows SIGTERM, not after 120 s")
  }

  @Test func outputBeyondTheLimitIsDroppedAndReported() async throws {
    let r = try await runner.run(sh("yes | head -c 200000", limit: 1000), timeout: .seconds(5))
    #expect(r.stdout.count == 1000, "kept exactly the limit")
    #expect(r.truncated, "truncation is reported")
  }

  @Test func aMissingExecutableThrows() async {
    await #expect(throws: (any Error).self) {
      _ = try await runner.run(ProcessSpec(executable: "/nonexistent/x"), timeout: .seconds(1))
    }
  }
}
