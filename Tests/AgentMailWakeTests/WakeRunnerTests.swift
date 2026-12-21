import AgentMailAdapters
import AgentMailKit
import AgentMailTestSupport
import AgentMailWake
import AgentMailWakeState
import Foundation
import Testing

private final class CountingSource: RowSource, @unchecked Sendable {
  private let lock = NSLock()
  private var reads = 0
  var count: Int { lock.withLock { reads } }
  func read() async -> SourceReading {
    lock.withLock { reads += 1 }
    return SourceReading()
  }
}

private struct QuietNotifier: Notifier {
  func allowedSince(_ date: Date) -> Bool { false }

  func show(_ notice: WakeNotice) async -> NotifyOutcome { .shown }
}

private final class ScriptedWatch: BinaryWatch, @unchecked Sendable {
  private let lock = NSLock()
  private var answers: [BinaryChange]
  init(_ answers: [BinaryChange]) { self.answers = answers }
  func check() -> BinaryChange { lock.withLock { answers.isEmpty ? .same : answers.removeFirst() } }
}

private final class Ticks: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  func next() -> Int {
    lock.withLock {
      value += 1; return value
    }
  }
}

struct WakeRunnerTests {
  private let folder = TemporaryFolder()
  private let list = CountingSource()
  private let files = CountingSource()

  private func runner(
    watch: (any BinaryWatch)? = nil, stopAfter ticks: Int, clock: Ticks = Ticks()
  ) throws -> WakeRunner {
    let master = try MasterFile.parse(Data(#"{"version":1,"families":{},"agents":{}}"#.utf8))
    let list = self.list
    let files = self.files
    let engine = WakeEngine(
      WakeDependencies(
        loadMaster: { master }, loadConfig: { nil }, makeListSource: { _ in list },
        makeFileSource: { _ in files }, notifier: QuietNotifier(),
        stateStore: WakeStateStore(path: folder.file("w/state.json")),
        heartbeat: HeartbeatFile(path: folder.file("w/heartbeat.json")),
        log: WakeLog(path: folder.file("w/log"))))
    return WakeRunner(
      engine: engine, lockPath: folder.file("w/lock"), watch: watch,
      log: WakeLog(path: folder.file("w/log")),
      now: { Date(timeIntervalSince1970: 1_800_000_000 + Double(clock.next()) * 15) },
      sleep: { _ in clock.next() < ticks * 2 })
  }

  @Test func test_theLoopTicksUntilTheSleepSaysStop() async throws {
    let status = try await runner(stopAfter: 4).run()

    #expect(status == 0, "a normal end")
    #expect(files.count >= 3, "it ticked several times")
  }

  @Test func test_anotherRunningInstance_isNotStartedTwice() async throws {
    let lease = try FlockWaiterLock(path: folder.file("w/lock")).acquire()
    defer { lease?.release() }

    let status = try await runner(stopAfter: 4).run()

    #expect(lease != nil, "the test holds the lock")
    #expect(status == 0, "exit without error: launchd must not see a failure")
    #expect(files.count == 0, "not a single tick")
  }

  @Test func test_theLockIsFreeAgainWhenTheLoopEnds() async throws {
    _ = try await runner(stopAfter: 2).run()

    let again = try FlockWaiterLock(path: folder.file("w/lock")).acquire()
    defer { again?.release() }
    #expect(again != nil, "a new run can start")
  }

  @Test func test_aReplacedTrustedProgram_endsTheLoopSoThatTheSupervisorStartsTheNewOne()
    async throws
  {
    let status = try await runner(watch: ScriptedWatch([.same, .replacedTrusted]), stopAfter: 100)
      .run()

    #expect(status == 0, "an orderly end")
    #expect(files.count <= 3, "it did not go on ticking")
  }

  @Test func test_aReplacedProgramThatIsNotTrusted_isNotFollowed() async throws {
    let watch = ScriptedWatch([.replacedUntrusted, .replacedUntrusted, .replacedUntrusted])

    _ = try await runner(watch: watch, stopAfter: 5).run()

    #expect(files.count >= 4, "it keeps running on the image it started with")
    let log = try String(contentsOfFile: folder.file("w/log"), encoding: .utf8)
    #expect(log.components(separatedBy: "binary_untrusted").count == 2, "logged once")
  }
}

struct FileBinaryWatchTests {
  private let folder = TemporaryFolder()

  @Test func test_aProgramThatDidNotChange_isTheSame() throws {
    let path = folder.write("bin/mail-wake", "#!/bin/sh\n", mode: 0o700)

    #expect(FileBinaryWatch(path: path).check() == .same, "nothing happened")
  }

  @Test func test_aReplacedProgram_isReplacedAndTrustedWhenItPassesTheChecks() throws {
    let path = folder.write("bin/mail-wake", "#!/bin/sh\n", mode: 0o700)
    let watch = FileBinaryWatch(path: path)

    try FileManager.default.removeItem(atPath: path)
    folder.write("bin/mail-wake", "#!/bin/sh\necho new\n", mode: 0o700)

    #expect(watch.check() == .replacedTrusted, "a new file of the same owner")
  }

  @Test func test_aReplacedProgramThatOthersCanWrite_isNotTrusted() throws {
    let path = folder.write("bin/mail-wake", "#!/bin/sh\n", mode: 0o700)
    let watch = FileBinaryWatch(path: path)

    try FileManager.default.removeItem(atPath: path)
    folder.write("bin/mail-wake", "#!/bin/sh\necho new\n", mode: 0o722)

    #expect(watch.check() == .replacedUntrusted, "writable by others")
  }

  @Test func test_aReplacedProgramThatCannotBeRun_isNotTrusted() throws {
    let path = folder.write("bin/mail-wake", "#!/bin/sh\n", mode: 0o700)
    let watch = FileBinaryWatch(path: path)

    try FileManager.default.removeItem(atPath: path)
    folder.write("bin/mail-wake", "#!/bin/sh\necho new\n", mode: 0o600)

    #expect(watch.check() == .replacedUntrusted, "not executable")
  }

  @Test func test_aProgramThatIsGone_isNotTrusted() throws {
    let path = folder.write("bin/mail-wake", "#!/bin/sh\n", mode: 0o700)
    let watch = FileBinaryWatch(path: path)

    try FileManager.default.removeItem(atPath: path)

    #expect(watch.check() == .replacedUntrusted, "nothing to start")
  }
}
