import AgentMailAdapters
import AgentMailApplication
import AgentMailTestSupport
import Foundation
import Testing

@Suite(.timeLimit(.minutes(10))) struct ScriptSettingsSourceTests {
  private let folder = TemporaryFolder()

  private func source(timeout: Duration = .seconds(hangGuard)) -> ScriptSettingsSource {
    ScriptSettingsSource(
      directory: folder.path, runner: FoundationProcessRunner(), timeout: timeout)
  }

  private func fails(_ run: () async throws -> Data) async -> Bool {
    do {
      _ = try await run()
      return false
    } catch {
      return true
    }
  }

  @Test func returnsWhatTheScriptPrints() async throws {
    folder.write("agents_settings_a.sh", "echo '{\"version\":1}'\n", mode: 0o700)
    let data = try await source().run(agent: "a")
    #expect(String(decoding: data, as: UTF8.self) == "{\"version\":1}\n", "stdout is returned")
  }

  private final class RecordingRunner: ProcessRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Duration] = []
    var timeouts: [Duration] { lock.withLock { recorded } }

    func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
      lock.withLock { recorded.append(timeout) }
      return ProcessResult(
        status: 0, stdout: Data("{}".utf8), stderr: Data(), timedOut: false, truncated: false)
    }
  }

  @Test func theConfiguredTimeoutIsTheOneTheRunnerGets() async throws {
    folder.write("agents_settings_a.sh", "echo '{}'\n", mode: 0o700)
    let runner = RecordingRunner()
    let source = ScriptSettingsSource(
      directory: folder.path, runner: runner, timeout: .milliseconds(400))

    _ = try await source.run(agent: "a")

    #expect(runner.timeouts == [.milliseconds(400)], "the configured deadline: \(runner.timeouts)")
  }

  @Test func theScriptSeesOnlyAMinimalEnvironment() async throws {
    folder.write("agents_settings_a.sh", "echo \"$(env | sort | tr '\\n' ' ')\"\n", mode: 0o700)
    let text = String(decoding: try await source().run(agent: "a"), as: UTF8.self)
    #expect(text.contains("PATH=/usr/bin:/bin"), "a fixed PATH")
    #expect(text.contains("LC_ALL=C"), "a fixed locale")
    #expect(!text.contains("USER="), "nothing else of the caller's environment leaks in")
  }

  @Test func aMissingScriptFails() async {
    #expect(await fails { try await source().run(agent: "ghost") }, "no script, no document")
  }

  @Test func aFailingScriptFails() async {
    folder.write("agents_settings_a.sh", "echo '{}'; exit 1\n", mode: 0o700)
    #expect(await fails { try await source().run(agent: "a") }, "a non-zero exit is a failure")
  }

  @Test func aGroupWritableScriptIsNeverExecuted() async {
    let marker = folder.file("ran")
    folder.write("agents_settings_a.sh", "touch '\(marker)'; echo '{}'\n", mode: 0o770)
    #expect(await fails { try await source().run(agent: "a") }, "group-writable is refused")
    #expect(!folder.exists("ran"), "the refused script did not run")
  }

  @Test func aSymbolicLinkIsRefused() async throws {
    folder.write("real.sh", "echo '{}'\n", mode: 0o700)
    try FileManager.default.createSymbolicLink(
      atPath: folder.file("agents_settings_a.sh"), withDestinationPath: folder.file("real.sh"))
    #expect(await fails { try await source().run(agent: "a") }, "a link is not a regular file")
  }

  @Test func aHangingScriptTimesOut() async {
    folder.write("agents_settings_a.sh", "exec sleep 3600\n", mode: 0o700)
    let started = ContinuousClock.now
    #expect(
      await fails { try await source(timeout: .milliseconds(400)).run(agent: "a") }, "timed out")
    #expect(
      ContinuousClock.now - started < .seconds(hangGuard),
      "returns at the deadline, not after the sleep of an hour")
  }

  @Test func tooMuchOutputFails() async {
    folder.write("agents_settings_a.sh", "yes | head -c 400000\n", mode: 0o700)
    #expect(await fails { try await source().run(agent: "a") }, "output over 256 KiB is refused")
  }

  @Test func agentNamesThatEscapeTheFolderAreRefused() async {
    #expect(await fails { try await source().run(agent: "../x") }, "path traversal")
    #expect(await fails { try await source().run(agent: ".hidden") }, "leading dot")
    #expect(await fails { try await source().run(agent: "") }, "empty")
  }
}

@Suite(.timeLimit(.minutes(10))) struct JSONFileChannelCacheTests {
  private let folder = TemporaryFolder()

  @Test func aMissingFileIsNoCache() throws {
    let cache = JSONFileChannelCache(path: folder.file("cache.json"))
    #expect(try cache.loadLastGood() == nil, "nothing stored yet")
  }

  @Test func storeThenLoadRoundTripsAndKeepsThePrivateMode() throws {
    let cache = JSONFileChannelCache(path: folder.file("sub/cache.json"))
    try cache.store(Data("{\"x\":1}".utf8))
    #expect(try cache.loadLastGood() == Data("{\"x\":1}".utf8), "round trip")
    let attrs = try FileManager.default.attributesOfItem(atPath: folder.file("sub/cache.json"))
    #expect((attrs[.posixPermissions] as? Int) == 0o600, "owner-only file")
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.file("sub"))
    #expect(leftovers == ["cache.json"], "no temporary file is left behind")
  }

  @Test func aSecondStoreReplacesTheFirst() throws {
    let cache = JSONFileChannelCache(path: folder.file("cache.json"))
    try cache.store(Data("one".utf8))
    try cache.store(Data("two".utf8))
    #expect(try cache.loadLastGood() == Data("two".utf8), "the newest document wins")
  }
}
