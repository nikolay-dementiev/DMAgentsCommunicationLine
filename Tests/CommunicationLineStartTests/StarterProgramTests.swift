import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStart
import Darwin
import Foundation
import Testing

/// The life of `commline-starter`, on a store without a service: what ends it and what does not.
final class StarterProgramTests {
  private let folder: String
  private let store: String
  private let program: String

  init() throws {
    folder = "/tmp/clg-" + UUID().uuidString.prefix(8).lowercased()
    store = folder + "/store"
    program = folder + "/commline-starter"
    try FileManager.default.createDirectory(
      atPath: store + "/start", withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try install("first")
    try token("tok-1")
  }

  deinit { try? FileManager.default.removeItem(atPath: folder) }

  private func install(_ content: String, mode: mode_t = 0o755) throws {
    let made = program + ".new"
    FileManager.default.createFile(atPath: made, contents: Data(content.utf8))
    chmod(made, mode)
    try #require(rename(made, program) == 0, "installed")
  }

  private func token(_ value: String, mode: mode_t = 0o600) throws {
    let path = store + "/start/starter.token"
    FileManager.default.createFile(atPath: path, contents: Data((value + "\n").utf8))
    chmod(path, mode)
  }

  private struct Run {
    var status: Int32 = -1
    var out: [String] = []
    var err: [String] = []
    var looks = 0
  }

  /// Runs the program. `onPause` is called between two looks; the run is cancelled after
  /// `limit` looks, so that a program that does not end by itself still ends the test.
  private func run(
    _ arguments: [String]? = nil, limit: Int = 5, onPause: (Int) throws -> Void = { _ in }
  ) -> Run {
    var out: [String] = []
    var err: [String] = []
    var looks = 0
    var thrown: Error?
    let status = withoutActuallyEscaping(onPause) { onPause in
      StarterProgram.run(
        arguments: arguments ?? ["run", store],
        surroundings: StarterProgram.Surroundings(
          processes: NoProcess(), programPath: program, isCancelled: { looks >= limit },
          pause: { _ in
            looks += 1
            do { try onPause(looks) } catch { thrown = error }
          }, output: { out.append($0) }, complain: { err.append($0) }))
    }
    if let thrown { Issue.record(thrown) }
    return Run(status: status, out: out, err: err, looks: looks)
  }

  @Test func test_version_isPrintedAndNothingIsOpened() {
    let run = run(["--version"])

    #expect(run.status == 0, "ended well")
    #expect(run.out == [ProductVersion.current], "the version")
    #expect(!FileManager.default.fileExists(atPath: store + "/start/lock"), "no lock taken")
  }

  @Test(arguments: [[], ["run"], ["start", "/tmp/x"], ["run", "/tmp/x", "more"]])
  func test_otherArguments_areAUsageError(_ arguments: [String]) {
    let run = run(arguments)

    #expect(run.status == 64, "usage")
    #expect(run.err.first?.contains("usage") == true, "\(run.err)")
  }

  @Test func test_itLooks_untilItIsToldToEnd() {
    let run = run(limit: 3)

    #expect(run.status == 0 && run.looks == 3, "\(run.err)")
    #expect(FileManager.default.fileExists(atPath: store + "/start/state.json"), "it says so")
  }

  @Test(arguments: [mode_t(0o644), 0o620])
  func test_aTokenOthersCanReach_isNotUsed(_ mode: mode_t) throws {
    try token("tok-1", mode: mode)

    let run = run()

    #expect(run.status == 1 && run.looks == 0, "did not start")
    #expect(run.err.first?.contains("starter.token") == true, "\(run.err)")
    #expect(run.err.first?.contains("tok-1") == false, "the token is not said")
  }

  @Test func test_withoutAToken_itSaysSoAndEnds() throws {
    try FileManager.default.removeItem(atPath: store + "/start/starter.token")

    let run = run()

    #expect(run.status == 1 && run.looks == 0, "did not start")
    #expect(run.err.first?.contains("starter.token") == true, "\(run.err)")
  }

  @Test func test_aSecondStarterOfAStore_endsWithoutLooking() throws {
    let held = try StartFolder.open(
      storeFolder: URL(fileURLWithPath: store, isDirectory: true), complain: { _ in })
    try #require(held != nil, "held")

    let run = run()

    #expect(run.status == 0 && run.looks == 0, "nothing to do")
    #expect(run.err.first?.contains("another") == true, "\(run.err)")
    withExtendedLifetime(held) {}
  }

  /// The lock of a removed folder or file holds nobody back, so its holder ends.
  @Test func test_aLockFileThatIsNoLongerThere_endsTheRun() {
    let lock = store + "/start/lock"

    let run = run { look in
      if look == 2 { try FileManager.default.removeItem(atPath: lock) }
    }

    #expect(run.status == 0 && run.looks == 2, "ended at once")
  }

  @Test func test_anotherFileAtTheLockPath_endsTheRun() {
    let lock = store + "/start/lock"

    let run = run { look in
      guard look == 2 else { return }
      try FileManager.default.removeItem(atPath: lock)
      FileManager.default.createFile(atPath: lock, contents: Data())
    }

    #expect(run.status == 0 && run.looks == 2, "ended")
  }

  @Test func test_aReplacedProgram_endsTheRun() {
    let run = run { look in
      if look == 2 { try install("second") }
    }

    #expect(run.status == 0 && run.looks == 2, "the new one is started by the system")
  }

  @Test(arguments: [mode_t(0o777), 0o775, 0o644])
  func test_aReplacementThatCannotBeTrusted_doesNotEndTheRun(_ mode: mode_t) throws {
    let run = run { look in
      if look == 2 { try install("second", mode: mode) }
    }

    #expect(run.looks == 5, "the one that runs goes on")
    let log = try String(contentsOfFile: store + "/start/start.log", encoding: .utf8)
    #expect(log.components(separatedBy: "program_untrusted").count == 2, "said once: \(log)")
  }
}

private struct NoProcess: ProcessInspecting {
  func process(of id: Int32) -> RunningProcess? { nil }
}
