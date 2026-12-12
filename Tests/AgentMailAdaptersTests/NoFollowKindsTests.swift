import AgentMailAdapters
import AgentMailTestSupport
import Foundation
import Testing

@Suite struct NoFollowKindsTests {
  private let folder = TemporaryFolder()

  @Test func aPipeIsRefusedInsteadOfWaitedFor() throws {
    let pipe = folder.file("pipe")
    #expect(mkfifo(pipe, 0o600) == 0, "planted")
    let writer = open(pipe, O_RDWR)
    #expect(write(writer, "x", 1) == 1, "something to read")
    // Ends the wait of a reader that reads the pipe after all, so that the test ends.
    DispatchQueue.global().asyncAfter(deadline: .now() + 1) { close(writer) }

    let error = #expect(throws: NoFollow.Refusal.self) { try NoFollow.readData(pipe) }
    #expect(
      "\(String(describing: error))".contains("not a regular file"),
      "its kind: \(String(describing: error))")
  }

  @Test func aPipeWithoutAWriterIsNotWaitedFor() {
    let pipe = folder.file("quiet")
    #expect(mkfifo(pipe, 0o600) == 0, "planted")
    let rescue = PipeRescue(pipe)

    #expect(throws: NoFollow.Refusal.self) { try NoFollow.readData(pipe) }
    #expect(!rescue.finish(), "the open returned without a writer")
  }

  @Test func aPipeAtTheWaiterLockIsRefusedInsteadOfWaitedFor() {
    let pipe = folder.file("waiter.lock")
    #expect(mkfifo(pipe, 0o600) == 0, "planted")
    let rescue = PipeRescue(pipe)

    #expect(throws: (any Error).self) { try FlockWaiterLock(path: pipe).isHeld() }
    #expect(!rescue.finish(), "the open returned without a writer")
  }

  @Test func aFileThatCannotBeExaminedIsNotTakenForAMissingOne() throws {
    let path = folder.write("closed/ledger.jsonl", "{\"at_ms\":1,\"key\":\"mid:a\",\"v\":1}\n")
    let closed = folder.file("closed")
    #expect(chmod(closed, 0o000) == 0, "nothing inside can be examined")
    defer { chmod(closed, 0o700) }

    let snapshot = JSONLLedger(path: path, lockPath: folder.file("ledger.lock")).snapshot()

    #expect(snapshot.isDegraded, "the ledger is reported, not read as empty")
    #expect(throws: (any Error).self) {
      try JSONOutbox(directory: closed).load(mailID: "99999999-9999-4999-8999-999999999999")
    }
  }
}
