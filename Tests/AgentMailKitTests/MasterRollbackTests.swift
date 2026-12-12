import AgentMailApplication
import AgentMailDomain
import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

private struct Clock: WallClock { func nowMs() -> Int64 { 5000 } }

private struct ViewDisagrees: Error {}

/// A failed check of one writer must not undo what another writer committed in the meantime.
@Suite struct MasterRollbackTests {
  private let folder = TemporaryFolder()
  private var masterPath: String { folder.file("agents_settings.json") }

  private var store: MasterStore {
    MasterStore(directory: folder.path, writer: AtomicMasterWriter(), clock: Clock())
  }

  private func current() throws -> Data { try Data(contentsOf: URL(fileURLWithPath: masterPath)) }

  private func flipTo(_ mode: Mode, agent: String) throws -> Data {
    try MasterFile.parse(current()).settingMode(mode, for: agent)
  }

  private func entry(_ agent: String) -> FlipEntry {
    FlipEntry(tool: "mail-flip", agent: agent, family: "fam", from: "file", to: "dual")
  }

  @Test func aFailedCheckDoesNotEraseALaterCommit() async throws {
    try MasterFixture.data().write(to: URL(fileURLWithPath: masterPath))
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: masterPath)
    let first = try flipTo(.dual, agent: "alice")

    let failure = await #expect(throws: KitFailure.self) {
      try await store.commit(first, entry: entry("alice")) { _ in
        let second = try flipTo(.file, agent: "bob")
        try await store.commit(second, entry: entry("bob")) { _ in }
        throw ViewDisagrees()
      }
    }

    let master = try MasterFile.parse(current())
    #expect(master.agents["bob"]?.mode == .file, "the second writer's change is still there")
    #expect(failure?.code == "superseded", "and the first writer says why it did not undo")
    let history = try FileManager.default.contentsOfDirectory(atPath: folder.file("history"))
    #expect(!history.contains { $0.hasSuffix(".rejected.json") }, "nothing is filed as rejected")
  }
}
