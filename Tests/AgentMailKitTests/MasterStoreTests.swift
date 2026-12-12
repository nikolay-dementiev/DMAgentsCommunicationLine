import AgentMailApplication
import AgentMailDomain
import AgentMailKit
import AgentMailTestSupport
import CryptoKit
import Foundation
import Testing

private struct FixedClock: WallClock {
  let value: Int64
  func nowMs() -> Int64 { value }
}

private final class TickingClock: WallClock, @unchecked Sendable {
  private let lock = NSLock()
  private var current: Int64
  init(start: Int64) { current = start }
  func nowMs() -> Int64 {
    lock.withLock {
      current += 1; return current
    }
  }
}

/// Writes the wrong document, or a broken one, or fails after the temporary file: the faults a
/// verified write must report.
private struct FaultyWriter: MasterWriter {
  enum Fault { case wrongMode(Data), truncated, failsAfterTemporary }
  let fault: Fault
  func replace(master path: String, with data: Data) throws {
    switch fault {
    case .wrongMode(let other): try AtomicMasterWriter().replace(master: path, with: other)
    case .truncated:
      try AtomicMasterWriter().replace(master: path, with: Data(data.prefix(data.count / 2)))
    case .failsAfterTemporary:
      throw KitFailure(code: "write_failed", message: "injected failure after the temporary file")
    }
  }
}

/// Removes the master and then fails: the state a restore must repair even though it cannot read.
private struct VanishingWriter: MasterWriter {
  func replace(master path: String, with data: Data) throws {
    try FileManager.default.removeItem(atPath: path)
    throw KitFailure(code: "write_failed", message: "injected: the master vanished")
  }
}

/// The wrong way to write: truncate, pause, then write. Used to prove that the reader test can
/// fail.
private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  func increment() { lock.withLock { count += 1 } }
  var value: Int { lock.withLock { count } }
}

private struct InPlaceWriter: MasterWriter {
  func replace(master path: String, with data: Data) throws {
    let descriptor = open(path, O_WRONLY | O_TRUNC)
    guard descriptor >= 0 else { return }
    Blocking.pause(microseconds: 1500)
    _ = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    close(descriptor)
  }
}

/// Writes correctly but slowly, so that two commits overlap when nothing serialises them.
private struct SlowWriter: MasterWriter {
  func replace(master path: String, with data: Data) throws {
    Blocking.pause(milliseconds: 300)
    try AtomicMasterWriter().replace(master: path, with: data)
  }
}

@Suite struct MasterStoreTests {
  private let folder = TemporaryFolder()
  private var masterPath: String { folder.file("agents_settings.json") }

  private func seed() throws -> Data {
    let data = MasterFixture.data()
    try data.write(to: URL(fileURLWithPath: masterPath))
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: masterPath)
    return data
  }

  private func store(
    writer: any MasterWriter = AtomicMasterWriter(), clock: any WallClock = FixedClock(value: 5000)
  ) -> MasterStore {
    MasterStore(directory: folder.path, writer: writer, clock: clock)
  }

  private func flipTo(_ mode: Mode, agent: String = "alice") throws -> Data {
    try MasterFile.parse(Data(contentsOf: URL(fileURLWithPath: masterPath))).settingMode(
      mode, for: agent)
  }

  private func entry(_ mode: Mode = .dual) -> FlipEntry {
    FlipEntry(tool: "mail-flip", agent: "alice", family: "fam", from: "file", to: mode.rawValue)
  }

  private func logLines() -> [[String: Any]] {
    (folder.read("flips.log") ?? "").split(separator: "\n").compactMap {
      (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
    }
  }

  @Test func aCommitWritesTheNewVersionKeepsTheOldOneAndLogsIt() async throws {
    let old = try seed()
    let new = try flipTo(.dual)
    try await store().commit(new, entry: entry()) { _ in }
    #expect(try Data(contentsOf: URL(fileURLWithPath: masterPath)) == new, "the new master")
    let history = try FileManager.default.contentsOfDirectory(atPath: folder.file("history"))
    #expect(history.count == 1, "one previous version kept")
    #expect(
      try Data(contentsOf: URL(fileURLWithPath: folder.file("history/\(history[0])"))) == old,
      "the previous version is byte for byte there")
    let lines = logLines()
    #expect(lines.count == 1, "one flips.log line")
    let line = try #require(lines.first, "a line")
    #expect(line["v"] as? Int == 1, "version")
    #expect(line["result"] as? String == "ok", "result")
    #expect(line["tool"] as? String == "mail-flip", "tool")
    #expect(line["agent"] as? String == "alice", "agent")
    #expect(line["from"] as? String == "file", "from")
    #expect(line["to"] as? String == "dual", "to")
    #expect(line["at_ms"] as? Int == 5000, "time")
    #expect(
      line["master_sha256_before"] as? String != line["master_sha256_after"] as? String,
      "the hashes differ")
    #expect((line["master_sha256_after"] as? String)?.count == 64, "a sha256")
  }

  @Test func theMasterAndTheLogArePrivateFiles() async throws {
    _ = try seed()
    try await store().commit(try flipTo(.dual), entry: entry()) { _ in }
    let modes = ["agents_settings.json", "flips.log"].map {
      ((try? FileManager.default.attributesOfItem(atPath: folder.file($0)))?[.posixPermissions]
        as? NSNumber)?.intValue
    }
    #expect(modes == [0o600, 0o600], "owner read and write only")
  }

  @Test func historyOnlyGrowsAndEveryVersionStaysIntact() async throws {
    _ = try seed()
    let ticking = TickingClock(start: 100)
    var versions: [Data] = [try Data(contentsOf: URL(fileURLWithPath: masterPath))]
    for mode in [Mode.dual, .file, .dual] {
      try await store(clock: ticking).commit(try flipTo(mode), entry: entry(mode)) { _ in }
      versions.append(try Data(contentsOf: URL(fileURLWithPath: masterPath)))
    }
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.file("history")).sorted()
    #expect(names.count == 3, "one history file per commit, none removed")
    let stored = try names.map {
      try Data(contentsOf: URL(fileURLWithPath: folder.file("history/\($0)")))
    }
    for old in versions.dropLast() {
      #expect(stored.contains(old), "every previous version is still there")
    }
  }

  @Test func aReaderLoopingDuringRepeatedFlipsAlwaysParses() async throws {
    _ = try seed()
    let atomic = AtomicMasterWriter(pauseBetweenSteps: { Blocking.pause(microseconds: 1500) })
    let failures = try await readerFailures(writer: atomic, flips: 60)
    #expect(failures == 0, "no read ever saw a half-written master")
  }

  @Test func theReaderTestCanFailAgainstAnInPlaceWriter() async throws {
    _ = try seed()
    let failures = try await readerFailures(writer: InPlaceWriter(), flips: 60)
    #expect(failures > 0, "writing in place is caught by the same reader")
  }

  private func readerFailures(writer: any MasterWriter, flips: Int) async throws -> Int {
    let path = masterPath
    let stop = Flag()
    // A dedicated thread: a reader that waits for a free slot in the shared task pool can miss
    // every write when the whole suite runs at once, and the test then proves nothing.
    let counter = Counter()
    let finished = Flag()
    let reader = Thread {
      while !stop.isSet {
        guard let data = FileManager.default.contents(atPath: path),
          (try? MasterFile.parse(data)) != nil
        else {
          counter.increment()
          continue
        }
      }
      finished.set()
    }
    reader.start()
    let ticking = TickingClock(start: 1000)
    for index in 0..<flips {
      let mode: Mode = index % 2 == 0 ? .dual : .file
      try await store(writer: writer, clock: ticking).commit(
        try flipTo(mode), entry: entry(mode)
      ) { _ in }
    }
    stop.set()
    while !finished.isSet { try await Task.sleep(for: .milliseconds(5)) }
    return counter.value
  }

  @Test func aMasterThatChangedSinceItWasReadIsNotOverwritten() async throws {
    let read = try seed()
    let other = try flipTo(.dual, agent: "bob")  // someone else edited the file meanwhile
    try other.write(to: URL(fileURLWithPath: masterPath))
    await #expect(throws: KitFailure.self, "the stale edit is refused") {
      try await store().commit(try flipTo(.dual), entry: entry(), basedOn: read) { _ in }
    }
    #expect(try Data(contentsOf: URL(fileURLWithPath: masterPath)) == other, "their edit stays")
    #expect(logLines().last?["code"] as? String == "master_changed", "the refusal is logged")
  }

  @Test func aLogThatCannotBeWrittenAfterASuccessIsAWarningNotAFailure() async throws {
    _ = try seed()
    try FileManager.default.createDirectory(
      atPath: folder.file("flips.log"), withIntermediateDirectories: true)
    let warning = try await store().commit(try flipTo(.dual), entry: entry()) { _ in }
    #expect(warning?.contains("flips.log") == true, "the caller is told the log is missing")
    #expect(
      try MasterFile.parse(Data(contentsOf: URL(fileURLWithPath: masterPath))).agents["alice"]?.mode
        == .dual, "the change took effect")
  }

  @Test func aMasterThatVanishedDuringAFailedWriteIsRestored() async throws {
    let old = try seed()
    await #expect(throws: KitFailure.self, "the write failed") {
      try await store(writer: VanishingWriter()).commit(try flipTo(.dual), entry: entry()) { _ in }
    }
    #expect(
      try Data(contentsOf: URL(fileURLWithPath: masterPath)) == old, "the previous master is back")
  }

  @Test(arguments: [0o666, 0o664, 0o620])
  func aMasterOthersCanWriteIsNotTrusted(mode: Int) throws {
    _ = try seed()
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: masterPath)
    #expect(throws: KitFailure.self, "mode \(String(mode, radix: 8)) is refused") {
      try store().load()
    }
  }

  // MARK: - Verified writes

  private func verifyMode(_ expected: Mode) -> @Sendable (String) async throws -> Void {
    let path = masterPath
    return { _ in
      let data = try Data(contentsOf: URL(fileURLWithPath: path))
      guard try MasterFile.parse(data).agents["alice"]?.mode == expected else {
        throw KitFailure(code: "readback_mismatch", message: "the master does not hold the mode")
      }
    }
  }

  @Test func aWriteThatLandsTheWrongModeIsAFailureAndTheMasterIsRestored() async throws {
    let old = try seed()
    let wrong = try flipTo(.file)  // a writer that stores something other than what was meant
    let store = store(writer: FaultyWriter(fault: .wrongMode(wrong)))
    await #expect(throws: KitFailure.self, "the read-back catches a wrong mode") {
      try await store.commit(try flipTo(.dual), entry: entry()) { _ in
        try await verifyMode(.dual)("alice")
      }
    }
    #expect(try Data(contentsOf: URL(fileURLWithPath: masterPath)) == old, "the master is restored")
    #expect(logLines().last?["result"] as? String == "failed", "the failure is logged")
    #expect(logLines().last?["code"] as? String == "readback_mismatch", "with its code")
  }

  @Test func aTruncatedWriteIsAFailureAndTheMasterIsRestored() async throws {
    let old = try seed()
    let store = store(writer: FaultyWriter(fault: .truncated))
    await #expect(throws: KitFailure.self, "a truncated document fails the read-back") {
      try await store.commit(try flipTo(.dual), entry: entry()) { _ in
        try await verifyMode(.dual)("alice")
      }
    }
    #expect(try Data(contentsOf: URL(fileURLWithPath: masterPath)) == old, "restored")
  }

  @Test func aWriterThatFailsLeavesTheMasterUntouchedAndLogsIt() async throws {
    let old = try seed()
    let store = store(writer: FaultyWriter(fault: .failsAfterTemporary))
    await #expect(throws: KitFailure.self, "the write error reaches the caller") {
      try await store.commit(try flipTo(.dual), entry: entry()) { _ in }
    }
    #expect(try Data(contentsOf: URL(fileURLWithPath: masterPath)) == old, "unchanged")
    #expect(logLines().last?["code"] as? String == "write_failed", "logged with its code")
  }

  @Test func aStoreThatSkippedTheReadBackWouldHaveReportedSuccess() async throws {
    _ = try seed()
    let wrong = try flipTo(.file)
    let store = store(writer: FaultyWriter(fault: .wrongMode(wrong)))
    // Without a verifying closure the wrong write goes through: this is the behaviour the
    // read-back exists to prevent, shown here so that the two tests above cannot pass vacuously.
    try await store.commit(try flipTo(.dual), entry: entry()) { _ in }
    #expect(
      try MasterFile.parse(Data(contentsOf: URL(fileURLWithPath: masterPath)))
        .agents["alice"]?.mode == .file, "the wrong mode was stored")
  }

  @Test func theLogNamesNoTokenAndNoBody() async throws {
    _ = try seed()
    try await store().commit(try flipTo(.dual), entry: entry()) { _ in }
    let text = folder.read("flips.log") ?? ""
    #expect(!text.contains("token"), "no token path or word in the log")
  }

  // MARK: - An unreadable master is recorded as unreadable

  @Test func aMasterThatCannotBeReadAfterACommitIsLoggedAsUnreadableNotAsAHashOfNothing()
    async throws
  {
    _ = try seed()
    let new = try flipTo(.dual)
    let path = masterPath

    try await store().commit(new, entry: entry()) { _ in
      try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
    }
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }

    let line = try #require(logLines().last, "the attempt is logged")
    let emptyHash = SHA256.hash(data: Data()).map { String(format: "%02x", $0) }.joined()
    #expect(line["master_sha256_after"] as? String == "unreadable", "the marker, not a hash")
    #expect(line["master_sha256_after"] as? String != emptyHash, "never the hash of nothing")
    #expect(
      (line["master_sha256_before"] as? String)?.count == 64, "the version before is still hashed")
  }

  /// What happened to the master between the write and the failed check.
  enum Loss: CaseIterable, Sendable { case unreadable, gone, link }

  @Test(arguments: Loss.allCases)
  func aFailedCheckOnAMasterThatCannotBeReadDoesNotUndoIt(loss: Loss) async throws {
    let old = try seed()
    let new = try flipTo(.dual)
    let path = masterPath
    let elsewhere = folder.file("elsewhere.json")

    let failure = await #expect(throws: KitFailure.self) {
      try await store().commit(new, entry: entry()) { _ in
        switch loss {
        case .unreadable:
          try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        case .gone: try FileManager.default.removeItem(atPath: path)
        case .link:
          try FileManager.default.moveItem(atPath: path, toPath: elsewhere)
          try FileManager.default.createSymbolicLink(
            atPath: path, withDestinationPath: elsewhere)
        }
        throw KitFailure(code: "readback_mismatch", message: "the view shows the old mode")
      }
    }

    #expect(failure?.code == "not_undone", "it says the change was not undone")
    #expect(failure?.message.contains("the view shows the old mode") == true, "and why it failed")
    switch loss {
    case .unreadable:
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
      #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == new, "nothing was renamed over")
    case .gone:
      #expect(!FileManager.default.fileExists(atPath: path), "nothing was put back")
    case .link:
      #expect(
        try FileManager.default.destinationOfSymbolicLink(atPath: path) == elsewhere,
        "the link another tool made is left")
    }
    #expect(old != new, "the two versions differ")
  }

  @Test func aRejectedCopyThatCannotBeKeptIsSaid() async throws {
    let old = try seed()
    let path = masterPath
    let history = folder.file("history")
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: history)
    }

    let failure = await #expect(throws: KitFailure.self) {
      try await store().commit(try flipTo(.dual), entry: entry()) { _ in
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: history)
        throw KitFailure(code: "readback_mismatch", message: "the view shows the old mode")
      }
    }

    #expect(
      failure?.message.contains("rejected copy") == true,
      "the missing rejected copy is said: \(failure?.message ?? "")")
    #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == old, "the change is still undone")
  }

  // MARK: - Two writers and the history folder

  @Test func twoCommitsBasedOnTheSameVersionLetOneWinAndRefuseTheOther() async throws {
    let old = try seed()
    let first = try flipTo(.dual, agent: "alice")
    let second = try flipTo(.commline, agent: "bob")
    let store = store(writer: SlowWriter())

    async let one: Result<String?, KitFailure> = commit(store, first, basedOn: old, agent: "alice")
    async let two: Result<String?, KitFailure> = commit(store, second, basedOn: old, agent: "bob")
    let results = await [one, two]

    let failures = results.compactMap { result -> KitFailure? in
      if case .failure(let failure) = result { return failure }
      return nil
    }
    #expect(failures.count == 1, "exactly one commit is refused: \(results)")
    #expect(failures.first?.code == "master_changed", "the refused one says master_changed")
    let final = try Data(contentsOf: URL(fileURLWithPath: masterPath))
    #expect(final == first || final == second, "the master is one winner's version, not a mix")
  }

  private func commit(_ store: MasterStore, _ data: Data, basedOn: Data, agent: String) async
    -> Result<String?, KitFailure>
  {
    do {
      let warning = try await store.commit(
        data,
        entry: FlipEntry(
          tool: "mail-flip", agent: agent, family: "fam", from: "file", to: "dual"),
        basedOn: basedOn
      ) { _ in }
      return .success(warning)
    } catch let failure as KitFailure {
      return .failure(failure)
    } catch {
      return .failure(KitFailure(code: "other", message: "\(error)"))
    }
  }

  @Test func anExistingHistoryFolderIsTightenedToOwnerOnly() async throws {
    _ = try seed()
    let history = folder.file("history")
    try FileManager.default.createDirectory(
      atPath: history, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o777])
    try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: history)

    try await store().commit(try flipTo(.dual), entry: entry()) { _ in }

    let mode =
      (try FileManager.default.attributesOfItem(atPath: history)[.posixPermissions] as? Int ?? 0)
      & 0o777
    #expect(mode == 0o700, "history is owner-only after a commit: \(String(mode, radix: 8))")
  }

  @Test func aHistoryFolderThatIsALinkRefusesTheChangeAndWritesNothing() async throws {
    let old = try seed()
    let elsewhere = folder.file("elsewhere")
    try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: folder.file("history"), withDestinationPath: elsewhere)

    do {
      try await store().commit(try flipTo(.dual), entry: entry()) { _ in }
      Issue.record("a link as the history folder must refuse the change")
    } catch let failure as KitFailure {
      #expect(failure.code == "history_failed", "named by its code: \(failure.code)")
    }
    #expect(
      try Data(contentsOf: URL(fileURLWithPath: masterPath)) == old, "the master is untouched")
    #expect(
      try FileManager.default.contentsOfDirectory(atPath: elsewhere).isEmpty,
      "nothing was written through the link")
  }
}

private final class Flag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false
  var isSet: Bool { lock.withLock { value } }
  func set() { lock.withLock { value = true } }
}
