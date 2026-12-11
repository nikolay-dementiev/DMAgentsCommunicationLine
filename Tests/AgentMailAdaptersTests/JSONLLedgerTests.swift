import AgentMailAdapters
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

@Suite struct JSONLLedgerTests {
  private let folder = TemporaryFolder()
  private let a = ItemKey(mailID: "11111111-1111-1111-1111-111111111111")
  private let b = ItemKey(filePosition: 12, headerHash: "abcd1234")

  private func ledger(lockTimeout: TimeInterval = 5) -> JSONLLedger {
    JSONLLedger(
      path: folder.file("state/ledger.jsonl"), lockPath: folder.file("state/ledger.lock"),
      lockTimeout: lockTimeout, now: { Date(timeIntervalSince1970: 1_000) })
  }

  @Test func aMissingFileIsAnEmptyLedger() {
    let s = ledger().snapshot()
    #expect(s.handled.isEmpty && !s.isDegraded, "nothing handled, nothing wrong")
  }

  @Test func handledKeysSurviveAReload() throws {
    try ledger().markHandled(a)
    try ledger().markHandled(b)
    let s = ledger().snapshot()
    #expect(s.contains(a), "a Mail-Id key is handled")
    #expect(s.contains(b), "a positional key is handled")
    #expect(s.handled == ["mid:\(a.value)", "pos:file:12:abcd1234"], "ledger spelling")
    #expect(!s.contains(ItemKey(mailID: "22222222-2222-2222-2222-222222222222")), "others are not")
  }

  @Test func theFileIsPrivateAndHoldsOneLinePerKey() throws {
    try ledger().markHandled(a)
    let attrs = try FileManager.default.attributesOfItem(atPath: folder.file("state/ledger.jsonl"))
    #expect((attrs[.posixPermissions] as? Int) == 0o600, "owner-only")
    let text = folder.read("state/ledger.jsonl") ?? ""
    #expect(
      text == "{\"at_ms\":1000000,\"key\":\"mid:\(a.value)\",\"v\":1}\n",
      "one sorted-key JSON object per line")
  }

  @Test func aCorruptMiddleLineIsSkippedAndNeverHidesTheRest() throws {
    try ledger().markHandled(a)
    var text = folder.read("state/ledger.jsonl") ?? ""
    text += "this is not json\n{\"v\":2,\"key\":\"mid:zzz\",\"at_ms\":1}\n"
    folder.write("state/ledger.jsonl", text)
    try ledger().markHandled(b)
    let s = ledger().snapshot()
    #expect(s.contains(a) && s.contains(b), "valid lines on both sides are still read")
    #expect(!s.handled.contains("mid:zzz"), "an unknown version line is not trusted")
    #expect(s.unreadableLines == 2, "both bad lines are counted")
    #expect(s.isDegraded, "the degradation is reported")
  }

  @Test func aTornLastLineIsSkipped() {
    folder.write(
      "state/ledger.jsonl",
      "{\"at_ms\":1,\"key\":\"mid:\(a.value)\",\"v\":1}\n{\"at_ms\":2,\"key\":\"mid:half")
    let s = ledger().snapshot()
    #expect(s.contains(a), "the complete line counts")
    #expect(s.unreadableLines == 1, "the torn tail is counted, not trusted")
  }

  @Test func anUnreadableFileMeansNothingIsHandled() {
    folder.write(
      "state/ledger.jsonl", "{\"at_ms\":1,\"key\":\"mid:\(a.value)\",\"v\":1}\n", mode: 0o000)
    let s = ledger().snapshot()
    #expect(s.handled.isEmpty, "unreadable must fail toward showing items")
    #expect(s.unreadableReason != nil, "and say why")
  }

  @Test func aHeldLockMakesMarkingFailInsteadOfBlockingForever() throws {
    let held = open(folder.file("state/ledger.lock"), O_RDWR | O_CREAT, 0o600)
    try? FileManager.default.createDirectory(
      atPath: folder.file("state"), withIntermediateDirectories: true)
    let again = open(folder.file("state/ledger.lock"), O_RDWR | O_CREAT, 0o600)
    #expect(flock(again, LOCK_EX) == 0, "the test holds the lock")
    #expect(throws: (any Error).self, "marking must give up when the lock stays held") {
      try ledger(lockTimeout: 0.3).markHandled(a)
    }
    close(again)
    close(held)
    #expect(!ledger().snapshot().contains(a), "nothing was written without the lock")
  }

  @Test func anAppendAfterATornLastLineStartsOnANewLine() throws {
    folder.write("state/ledger.jsonl", "{\"v\":1,\"ke")
    try ledger().markHandled(a)
    let snapshot = ledger().snapshot()
    #expect(snapshot.contains(a), "the new record is not fused into the torn fragment")
    #expect(snapshot.unreadableLines == 1, "the fragment itself stays counted: \(snapshot)")
  }
}
