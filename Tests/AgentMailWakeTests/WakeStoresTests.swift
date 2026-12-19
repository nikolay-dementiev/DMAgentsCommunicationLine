import AgentMailTestSupport
import AgentMailWake
import AgentMailWakeState
import Foundation
import Testing

struct WakeStoresTests {
  private let folder = TemporaryFolder()
  private var path: String { folder.file("w/state.json") }
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  @Test func test_aSavedState_loadsBack_andTheFileIsPrivate() throws {
    var state = WakeState()
    state.heldBack = 3
    state.failures["s"] = SourceFailure(since: now)
    let store = WakeStateStore(path: path)

    try store.save(state)

    #expect(store.load().state == state, "the same state")
    var info = stat()
    #expect(lstat(path, &info) == 0 && info.st_mode & 0o077 == 0, "no access for others")
  }

  @Test func test_noFile_isAnEmptyStateWithoutANote() {
    let loaded = WakeStateStore(path: path).load()

    #expect(loaded.state == WakeState(), "empty")
    #expect(loaded.note == nil, "a first run is not a fault")
  }

  @Test func test_aCorruptOrOversizedOrForeignFile_isAnEmptyStateWithANote() throws {
    folder.write("w/state.json", "{ torn")
    #expect(WakeStateStore(path: path).load().note == "state_reset", "corrupt")

    let valid = try JSONEncoder().encode(WakeState())
    folder.write(
      "w/state.json",
      String(decoding: valid, as: UTF8.self) + String(repeating: " ", count: WakeLimits.stateBytes))
    #expect(WakeStateStore(path: path).load().note == "state_reset", "over the limit")

    try WakeStateStore(path: path).save(WakeState())
    let foreign = WakeStateStore(path: path, callerID: getuid() &+ 1).load()
    #expect(foreign.note == "state_reset", "owned by someone else")
    #expect(foreign.state == WakeState(), "and not trusted")
  }

  @Test func test_aStateOfAnotherVersion_isReset() throws {
    let valid = try JSONEncoder().encode(WakeState())
    let other = String(decoding: valid, as: UTF8.self).replacingOccurrences(
      of: "\"version\":1", with: "\"version\":2")
    folder.write("w/state.json", other)
    #expect(other.contains("\"version\":2"), "the fixture is a complete state of version 2")

    #expect(WakeStateStore(path: path).load().note == "state_reset", "an unknown version")
  }

  @Test func test_theLog_keepsOneLinePerRecord_andIsCapped() throws {
    let log = WakeLog(path: folder.file("w/log"), limit: 200)

    for index in 0..<30 { log.record(category: "c\(index)", source: "s", at: now) }

    let text = try String(contentsOfFile: folder.file("w/log"), encoding: .utf8)
    #expect(text.utf8.count <= 200, "the file stays near its limit")
    #expect(text.hasSuffix("c29 s\n"), "the newest line is kept")
    #expect(text.split(separator: "\n").allSatisfy { $0.count < 80 }, "one short line each")
  }
}
