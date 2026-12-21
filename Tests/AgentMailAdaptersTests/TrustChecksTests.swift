import AgentMailCommlineChannel
import AgentMailShared
import AgentMailApplication
import AgentMailTestSupport
import Foundation
import Testing

@Suite struct TrustChecksTests {
  private let folder = TemporaryFolder()
  private let stranger = getuid() &+ 1

  private func failsToRun(_ source: ScriptSettingsSource) async -> Bool {
    do {
      _ = try await source.run(agent: "a")
      return false
    } catch {
      return true
    }
  }

  private func plantScript() -> String {
    folder.write("agents_settings_a.sh", "touch '\(folder.file("ran"))'; echo '{}'\n", mode: 0o700)
  }

  // MARK: - Settings folder

  @Test func aGroupWritableSettingsFolderIsNeverUsed() async throws {
    _ = plantScript()
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o770], ofItemAtPath: folder.path)
    let source = ScriptSettingsSource(directory: folder.path, runner: FoundationProcessRunner())
    #expect(await failsToRun(source), "a folder that others can write is refused")
    #expect(!folder.exists("ran"), "the script of a refused folder did not run")
  }

  @Test func aSettingsFolderOfAnotherOwnerIsNeverUsed() async {
    _ = plantScript()
    let source = ScriptSettingsSource(
      directory: folder.path, runner: FoundationProcessRunner(), callerID: stranger)
    #expect(await failsToRun(source), "a folder the caller does not own is refused")
    #expect(!folder.exists("ran"), "the script of a refused folder did not run")
  }

  @Test func aSymbolicLinkAsSettingsFolderIsNeverUsed() async throws {
    _ = plantScript()
    let link = "/tmp/am-link-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: folder.path)
    defer { try? FileManager.default.removeItem(atPath: link) }
    let source = ScriptSettingsSource(directory: link, runner: FoundationProcessRunner())
    #expect(await failsToRun(source), "a link in place of the folder is refused")
    #expect(!folder.exists("ran"), "the script behind a link did not run")
  }

  @Test func anOwnerOnlySettingsFolderStillWorks() async throws {
    _ = plantScript()
    let source = ScriptSettingsSource(directory: folder.path, runner: FoundationProcessRunner())
    _ = try await source.run(agent: "a")
    #expect(folder.exists("ran"), "the trusted folder runs its script")
  }

  // MARK: - Cache file

  @Test func aCacheOthersCanWriteIsIgnoredWithAReason() throws {
    let path = folder.write("cache.json", "{}", mode: 0o660)
    #expect(throws: (any Error).self, "a group-writable cache is not read") {
      _ = try JSONFileChannelCache(path: path).loadLastGood()
    }
  }

  @Test func aCacheOfAnotherOwnerIsIgnored() {
    let path = folder.write("cache.json", "{}")
    #expect(throws: (any Error).self, "a foreign-owned cache is not read") {
      _ = try JSONFileChannelCache(path: path, callerID: stranger).loadLastGood()
    }
  }

  @Test func aSymbolicLinkAsCacheIsIgnored() throws {
    let target = folder.write("real.json", "{}")
    let link = folder.file("cache.json")
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
    #expect(throws: (any Error).self, "a link in place of the cache is not followed") {
      _ = try JSONFileChannelCache(path: link).loadLastGood()
    }
  }

  @Test func aCacheInAStateFolderOthersCanWriteIsIgnored() throws {
    let path = folder.write("state/cache.json", "{}")
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o777], ofItemAtPath: folder.file("state"))
    #expect(throws: (any Error).self, "a state folder that others can write is not trusted") {
      _ = try JSONFileChannelCache(path: path).loadLastGood()
    }
  }

  @Test func aPrivateCacheStillLoadsAndAMissingOneIsNil() throws {
    let path = folder.write("cache.json", "{}")
    let loaded = try JSONFileChannelCache(path: path).loadLastGood()
    #expect(loaded == Data("{}".utf8), "a private cache loads")
    let missing = try JSONFileChannelCache(path: folder.file("none.json")).loadLastGood()
    #expect(missing == nil, "no cache is not a fault")
  }

  // MARK: - commline binary

  private final class Spy: ProcessRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }
    func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
      lock.withLock { count += 1 }
      return ProcessResult(
        status: 0, stdout: Data(), stderr: Data(), timedOut: false, truncated: false)
    }
  }

  private func guardRefuses(_ path: String, caller: UInt32? = nil) async -> Bool {
    let spy = Spy()
    let guarded = CommlineBinaryGuard(inner: spy, callerID: caller ?? getuid())
    let spec = ProcessSpec(executable: path, arguments: [], environment: [:])
    do {
      _ = try await guarded.run(spec, timeout: .seconds(1))
      return false
    } catch {
      return spy.calls == 0
    }
  }

  @Test func aRelativeBinaryPathIsNeverRun() async {
    #expect(await guardRefuses("commline"), "a bare name could be resolved through the PATH")
  }

  @Test func aBinaryOthersCanWriteIsNeverRun() async {
    let path = folder.write("commline", "#!/bin/sh\n", mode: 0o775)
    #expect(await guardRefuses(path), "a group-writable binary is refused")
  }

  @Test func aBinaryThatIsNotExecutableIsNeverRun() async {
    let path = folder.write("commline", "#!/bin/sh\n", mode: 0o600)
    #expect(await guardRefuses(path), "a file without the execute bit is refused")
  }

  @Test func aBinaryOfAnotherOwnerIsNeverRun() async {
    let path = folder.write("commline", "#!/bin/sh\n", mode: 0o755)
    #expect(await guardRefuses(path, caller: stranger), "a foreign, non-root owner is refused")
  }

  @Test func aTrustedBinaryIsRun() async throws {
    let path = folder.write("commline", "#!/bin/sh\n", mode: 0o755)
    let spy = Spy()
    let guarded = CommlineBinaryGuard(inner: spy, callerID: getuid())
    _ = try await guarded.run(
      ProcessSpec(executable: path, arguments: [], environment: [:]), timeout: .seconds(1))
    #expect(spy.calls == 1, "a binary that passes every check reaches the runner")
  }
}
