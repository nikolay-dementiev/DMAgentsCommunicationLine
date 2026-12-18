import AgentMailAdapters
import AgentMailApplication
import AgentMailTestSupport
import Darwin
import Foundation
import Testing

/// Waits, without holding a thread, until no process runs with that id.
private func isGone(_ pid: pid_t) async -> Bool {
  await eventually { kill(pid, 0) != 0 && errno == ESRCH }
}

private func shell(_ script: String, limit: Int = 1_048_576) -> ProcessSpec {
  ProcessSpec(
    executable: "/bin/bash", arguments: ["-c", script],
    environment: ["PATH": "/usr/bin:/bin", "MARK": "set"], outputLimit: limit)
}

/// A child is a process group of its own, and the whole group ends with it.
@Suite(.timeLimit(.minutes(10))) struct ProcessGroupRunnerTests {
  private let groups = ProcessGroups()
  private var runner: ProcessGroupRunner { ProcessGroupRunner(groups: groups) }

  private func pid(_ result: ProcessResult) throws -> pid_t {
    let text = String(decoding: result.stdout, as: UTF8.self)
    return try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), "\(text)")
  }

  @Test func test_run_returnsBothStreamsTheStatusAndOnlyTheGivenEnvironment() async throws {
    let result = try await runner.run(
      shell("echo \"$MARK-${HOME-none}\"; echo no >&2; exit 3"), timeout: .seconds(hangGuard))

    #expect(String(decoding: result.stdout, as: UTF8.self) == "set-none\n", "the environment")
    #expect(String(decoding: result.stderr, as: UTF8.self) == "no\n", "standard error")
    #expect(result.status == 3 && !result.timedOut && !result.truncated, "\(result)")
  }

  /// A script with a watchdog of its own has to be able to end what it started.
  @Test func test_run_theChildCanEndItsOwnChild() async throws {
    let result = try await runner.run(
      shell("sleep 3600 & p=$!; kill -TERM $p; wait $p; echo $?"), timeout: .seconds(hangGuard))

    let answer = String(decoding: result.stdout, as: UTF8.self)
    #expect(answer == "143\n", "ended by SIGTERM, not left to sleep: \(answer)")
  }

  /// The program is ending: what it starts now would be left behind.
  @Test func test_run_afterKillAll_startsNothing() async throws {
    let folder = TemporaryFolder()
    groups.killAll()

    await #expect(throws: (any Error).self) {
      try await runner.run(shell("touch '\(folder.file("started"))'"), timeout: .seconds(hangGuard))
    }
    #expect(!folder.exists("started"), "no child")
  }

  @Test func test_run_readsALargeOutputToItsEnd() async throws {
    let result = try await runner.run(
      shell("head -c 500000 /dev/zero"), timeout: .seconds(hangGuard))

    #expect(result.stdout.count == 500_000 && !result.truncated, "\(result.stdout.count)")
  }

  @Test func test_run_overTheLimit_saysTheOutputIsCut() async throws {
    let result = try await runner.run(
      shell("head -c 2000 /dev/zero", limit: 1000), timeout: .seconds(hangGuard))

    #expect(result.stdout.count == 1000 && result.truncated, "\(result.stdout.count)")
  }

  @Test func test_run_afterTheChildEnds_killsWhatItLeftRunning() async throws {
    let result = try await runner.run(
      shell("sleep 3600 >/dev/null 2>&1 & echo $!"), timeout: .seconds(hangGuard))

    let background = try pid(result)
    defer { kill(background, SIGKILL) }
    #expect(await isGone(background), "the background process ends with its parent")
  }

  @Test func test_run_atTheDeadline_killsTheWholeGroup() async throws {
    let folder = TemporaryFolder()
    defer { withExtendedLifetime(folder) {} }
    let said = folder.file("said")
    let started = ContinuousClock.now

    let result = try await runner.run(
      shell("sleep 3600 & echo $!; echo $! > '\(said).tmp'; mv '\(said).tmp' '\(said)'; wait"),
      timeout: .milliseconds(300))

    #expect(result.timedOut, "\(result)")
    #expect(ContinuousClock.now - started < .seconds(hangGuard), "no wait for the sleep of an hour")
    // A shell that was ended before it said the id had started nothing to look for; one that said
    // it has written the id to the output already.
    if FileManager.default.fileExists(atPath: said) {
      let grandchild = try pid(result)
      defer { kill(grandchild, SIGKILL) }
      #expect(await isGone(grandchild), "the grandchild too")
    }
  }

  /// A descendant that left the group still holds the pipe: the output may be missing its end.
  @Test func test_run_whenThePipeStaysOpen_saysTheOutputIsCut() async throws {
    // The descendant says its id only after it has left the group, so the end of the group cannot
    // take it along, however slowly the two processes run.
    let escape = """
      perl -MPOSIX -e 'pipe(R, W); my $p = fork; if (!$p) { close R; POSIX::setsid(); close W; \
      sleep 3600; exit 0 } close W; my $gone = <R>; print $p'
      """

    let result = try await runner.run(shell(escape), timeout: .seconds(hangGuard))
    let descendant = try pid(result)
    defer { kill(descendant, SIGKILL) }

    #expect(result.truncated, "a short read is said: \(result)")
  }

  @Test func test_run_ofAProgramThatCannotStart_throws() async throws {
    await #expect(throws: (any Error).self) {
      try await runner.run(ProcessSpec(executable: "/nonexistent"), timeout: .seconds(hangGuard))
    }
  }

  @Test func test_killAll_endsARunningChild() async throws {
    let runner = runner
    async let result = runner.run(shell("sleep 3600"), timeout: .seconds(hangGuard))
    while groups.isEmpty { try await Task.sleep(for: .milliseconds(10)) }

    groups.killAll()

    #expect(try await result.status != 0, "killed")
    #expect(groups.isEmpty, "and forgotten")
  }
}

/// Either the deadline ends the program or the program commits to its output, never both.
@Suite(.timeLimit(.minutes(10))) struct HardDeadlineTests {
  private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.withLock { value += 1 } }
    var total: Int { lock.withLock { value } }
  }

  @Test func test_anExpiredDeadline_runsItsActionOnce_andRefusesACommit() async throws {
    let fired = Count()
    let expired = DispatchSemaphore(value: 0)
    let deadline = HardDeadline(after: .milliseconds(20)) {
      fired.add()
      expired.signal()
    }

    let ran = await OffPool.blocking { expired.wait(timeout: .now() + hangGuard) == .success }

    #expect(ran, "the action ran")
    // Time for a second run of the action to show itself.
    try await Task.sleep(for: .milliseconds(100))
    #expect(fired.total == 1, "expired")
    #expect(!deadline.commit(), "too late to commit")
  }

  @Test func test_aCommitBeforeTheDeadline_stopsIt() async throws {
    let fired = Count()
    let deadline = HardDeadline(after: .seconds(5)) { fired.add() }

    // A test thread that was held past the whole deadline is rightly refused.
    let committed = deadline.commit()
    #expect(committed || deadline.remaining == .zero, "refused only once the time is over")
    // Time is what is under test here: nothing may happen once the deadline has passed.
    try await Task.sleep(for: deadline.remaining + .milliseconds(200))

    #expect(fired.total == (committed ? 0 : 1), "a committed program is never ended")
  }

  @Test func test_remaining_shrinksAndNeverGoesBelowZero() async throws {
    let deadline = HardDeadline(after: .milliseconds(50)) {}
    let before = deadline.remaining
    try await Task.sleep(for: .milliseconds(100))

    #expect(before > .zero && before <= .milliseconds(50), "\(before)")
    #expect(deadline.remaining == .zero, "spent")
  }
}
