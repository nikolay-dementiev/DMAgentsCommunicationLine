import AgentMailApplication
import AgentMailDomain
import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

private final class FakeDirectory: CommlineDirectory, @unchecked Sendable {
  private let lock = NSLock()
  private var callCount = 0
  var answer: Result<[PrincipalInfo], KitFailure> = .success([])
  var starts: Result<StartStates, KitFailure> = .success(StartStates(known: false))
  var calls: Int { lock.withLock { callCount } }

  func startStates(channel: AgentSettings.CommlineChannel) async throws -> StartStates {
    try starts.get()
  }

  func principals(
    family: String?, channel: AgentSettings.CommlineChannel, observerTokenFile: String
  ) async throws -> [PrincipalInfo] {
    lock.withLock { callCount += 1 }
    return try answer.get()
  }
}

@Suite struct FlipChecksTests {
  private let folder = TemporaryFolder()
  private let stranger = getuid() &+ 1

  private func master(
    marker: Bool = true, tokenMode: Int? = 0o600, observer: Bool = true,
    commline: Bool = true
  ) throws -> MasterFile {
    let token = folder.file("tokens/pid-alice.token")
    if let tokenMode { folder.write("tokens/pid-alice.token", "secret", mode: tokenMode) }
    let observerPath = folder.file("observer.token")
    folder.write("observer.token", "obs", mode: 0o600)
    return try MasterFile.parse(
      MasterFixture.data { object in
        var families = object["families"] as? [String: Any] ?? [:]
        families["fam"] =
          observer ? ["observer_token_file": observerPath] : [String: Any]()
        object["families"] = families
        MasterFixture.edit(&object, agent: "alice") { entry in
          if commline {
            var channel = entry["commline"] as? [String: Any] ?? [:]
            channel["token_file"] = token
            entry["commline"] = channel
          } else {
            entry["commline"] = nil
          }
          if marker { entry["facade"] = ["reference_ms": 1, "verified_ms": 2] }
        }
      })
  }

  private func info(
    _ id: String = "pid-alice", enabled: Bool = true, pending: Int = 0
  ) -> PrincipalInfo {
    PrincipalInfo(
      id: id, family: "fam", role: "agent", name: "alice", enabled: enabled, pending: pending,
      listeningSinceMs: nil)
  }

  private func verdict(
    _ master: MasterFile, to mode: Mode, directory: FakeDirectory = FakeDirectory(),
    callerID: UInt32? = nil
  ) async throws -> FlipVerdict {
    try await FlipChecks(directory: directory, callerID: callerID ?? getuid())
      .verdict(master: master, agent: "alice", to: mode)
  }

  @Test func aFlipToFileIsAlwaysAllowedAndNeverCallsCommline() async throws {
    let directory = FakeDirectory()
    directory.answer = .failure(KitFailure(code: "commline_unreachable", message: "down"))
    let broken = try master(marker: false, tokenMode: 0o644)
    let result = try await verdict(broken, to: .file, directory: directory)
    #expect(result.refusal == nil, "nothing blocks a flip to file")
    #expect(directory.calls == 0, "commline is not asked")
  }

  @Test func aFlipToCommlineWithEveryCheckGreenPassesAndReportsPending() async throws {
    let directory = FakeDirectory()
    directory.answer = .success([info(pending: 3)])
    let result = try await verdict(try master(), to: .commline, directory: directory)
    #expect(result.refusal == nil, "all checks pass")
    #expect(result.commlinePending == 3, "the pending count is advisory information")
  }

  @Test func aMissingCommlineEntryIsRefused() async throws {
    let result = try await verdict(try master(commline: false), to: .dual)
    #expect(result.refusal?.code == "commline_entry_missing", "named by its code")
  }

  @Test func aMissingFacadeMarkerIsRefused() async throws {
    let result = try await verdict(try master(marker: false), to: .dual)
    #expect(result.refusal?.code == "facade_marker_missing", "named by its code")
  }

  @Test func aMarkerThatWasStartedButNeverVerifiedIsRefused() async throws {
    let started = try MasterFile.parse(
      MasterFixture.data {
        MasterFixture.edit(&$0, agent: "alice") { $0["facade"] = ["reference_ms": 5] }
      })
    let result = try await verdict(started, to: .dual)
    #expect(result.refusal?.code == "facade_marker_missing", "a begun marking is not a marker")
  }

  @Test func aMissingTokenFileIsRefused() async throws {
    let result = try await verdict(try master(tokenMode: nil), to: .dual)
    #expect(result.refusal?.code == "token_file_missing", "named by its code")
  }

  @Test(arguments: [0o644, 0o640, 0o660, 0o400, 0o700])
  func aTokenFileThatIsNotExactly0600IsRefused(mode: Int) async throws {
    let result = try await verdict(try master(tokenMode: mode), to: .dual)
    #expect(result.refusal?.code == "token_file_mode", "mode \(String(mode, radix: 8)) refused")
  }

  @Test func aSymbolicLinkAsTokenFileIsRefused() async throws {
    let real = folder.write("real.token", "secret", mode: 0o600)
    let master = try master(tokenMode: nil)
    try FileManager.default.createDirectory(
      atPath: folder.file("tokens"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: folder.file("tokens/pid-alice.token"), withDestinationPath: real)
    let result = try await verdict(master, to: .dual)
    #expect(result.refusal?.code == "token_file_mode", "a link is not a private regular file")
  }

  @Test func aTokenFileOfAnotherOwnerIsRefused() async throws {
    let result = try await verdict(try master(), to: .dual, callerID: stranger)
    #expect(result.refusal?.code == "token_file_mode", "a foreign owner is refused")
  }

  @Test func aFamilyWithoutAnObserverTokenCannotBeChecked() async throws {
    let result = try await verdict(try master(observer: false), to: .dual)
    #expect(result.refusal?.code == "observer_token_missing", "named by its code")
  }

  @Test func anUnknownPrincipalIsRefused() async throws {
    let directory = FakeDirectory()
    directory.answer = .success([info("pid-other")])
    let result = try await verdict(try master(), to: .dual, directory: directory)
    #expect(result.refusal?.code == "principal_unknown", "named by its code")
  }

  @Test func aDisabledPrincipalIsRefused() async throws {
    let directory = FakeDirectory()
    directory.answer = .success([info(enabled: false)])
    let result = try await verdict(try master(), to: .dual, directory: directory)
    #expect(result.refusal?.code == "principal_disabled", "named by its code")
  }

  @Test func theFirstFailingCheckIsTheOneReported() async throws {
    let result = try await verdict(try master(marker: false, tokenMode: 0o644), to: .dual)
    #expect(result.refusal?.code == "facade_marker_missing", "marker is checked before the token")
  }

  @Test func aCommlineThatCannotAnswerIsAFailureNotARefusal() async throws {
    let directory = FakeDirectory()
    directory.answer = .failure(KitFailure(code: "commline_unreachable", message: "down"))
    await #expect(throws: KitFailure.self, "the caller must see a failure, exit 1") {
      _ = try await verdict(try master(), to: .dual, directory: directory)
    }
  }

  @Test func aRefusalNeverNamesTheTokenFilePath() async throws {
    let world = try ToolWorld()
    try FileManager.default.removeItem(atPath: "\(world.root)/tokens/pid-bob.token")
    let result = await world.run(.flip, ["bob", "commline"], terminal: ScriptedTerminal())
    let refusal = try #require(
      world.logLines().last, "the refusal is logged")
    #expect(
      !(refusal["detail"] as? String ?? "").contains("tokens/"), "the log holds no token path")
    #expect(!(result.stderr + result.stdout).contains("tokens/"), "the output holds no token path")
  }
}
