import AgentMailKit
import AgentMailTestSupport
import AgentMailWakeState
import Foundation
import Testing

struct HeartbeatFileTests {
  private let folder = TemporaryFolder()
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private var path: String { folder.file("w/heartbeat.json") }

  @Test func test_aWrittenBeat_isFreshUntilThreeListIntervalsPass() throws {
    let file = HeartbeatFile(path: path)
    try file.write(at: now)

    let limit = WakeLimits.listInterval * Double(WakeLimits.heartbeatIntervals)
    #expect(file.state(now: now.addingTimeInterval(limit - 1)) == .fresh, "inside the limit")
    #expect(file.state(now: now.addingTimeInterval(limit)) == .stale, "at the limit")
  }

  @Test func test_noFile_isAbsent() {
    #expect(HeartbeatFile(path: path).state(now: now) == .absent, "mail-wake never ran")
  }

  @Test func test_aBeatFromTheFuture_isStale() throws {
    let file = HeartbeatFile(path: path)
    try file.write(at: now.addingTimeInterval(3600))

    #expect(file.state(now: now) == .stale, "a clock that went back is not a living program")
  }

  @Test func test_garbage_aLink_andAFileOfAnotherOwner_areUnreadable() throws {
    folder.write("w/heartbeat.json", "not json")
    #expect(HeartbeatFile(path: path).state(now: now) == .unreadable, "not json")

    let atMs = Int(now.timeIntervalSince1970 * 1000)
    folder.write("w/heartbeat.json", "{\"version\":2,\"at_ms\":\(atMs)}")
    #expect(HeartbeatFile(path: path).state(now: now) == .unreadable, "another version")

    try FileManager.default.removeItem(atPath: path)
    try FileManager.default.createSymbolicLink(
      atPath: path, withDestinationPath: folder.file("elsewhere"))
    #expect(HeartbeatFile(path: path).state(now: now) == .unreadable, "a link")

    try FileManager.default.removeItem(atPath: path)
    try HeartbeatFile(path: path).write(at: now)
    #expect(
      HeartbeatFile(path: path, callerID: getuid() &+ 1).state(now: now) == .unreadable,
      "owned by someone else")
  }

  @Test func test_theFileIsPrivate() throws {
    try HeartbeatFile(path: path).write(at: now)

    var info = stat()
    #expect(lstat(path, &info) == 0, "it exists")
    #expect(info.st_mode & 0o077 == 0, "no access for group or others")
  }
}
