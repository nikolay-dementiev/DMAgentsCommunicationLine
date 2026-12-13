import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

private final class Complaints: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String] = []
  func add(_ text: String) { lock.withLock { items.append(text) } }
  var all: [String] { lock.withLock { items } }
}

private let instant = Date(timeIntervalSince1970: 1_796_203_500.123)

private func makeLog(
  _ folder: TemporaryFolder, complaints: Complaints = Complaints(), path: String? = nil
)
  -> JSONLEventLog
{
  JSONLEventLog(
    path: path ?? folder.file("state/events.jsonl"), op: "send", now: { instant },
    complain: { complaints.add($0) })
}

private func lines(_ folder: TemporaryFolder) throws -> [[String: Any]] {
  let text = folder.read("state/events.jsonl") ?? ""
  return try text.split(separator: "\n").map {
    try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
  }
}

@Suite struct JSONLEventLogTests {
  @Test func anEventIsOneLineWithTheDocumentedFields() throws {
    let folder = TemporaryFolder()
    makeLog(folder).record(
      Event(kind: "failover", channel: .commline, detail: "down", mailID: "mid-1"))
    let records = try lines(folder)
    try #require(records.count == 1, "one line per event")
    let line = records[0]
    #expect(
      Set(line.keys) == ["v", "at_ms", "op", "kind", "channel", "detail", "mail_id"],
      "keys: \(line.keys.sorted())")
    #expect(line["v"] as? Int == 1, "version 1")
    #expect(line["at_ms"] as? Int == 1_796_203_500_123, "milliseconds since the epoch")
    #expect(line["op"] as? String == "send", "the operation of this process")
    #expect(line["kind"] as? String == "failover", "kind")
    #expect(line["channel"] as? String == "commline", "channel")
    #expect(line["detail"] as? String == "down", "detail")
    #expect(line["mail_id"] as? String == "mid-1", "mail id")
  }

  @Test func absentFieldsAreNull() throws {
    let folder = TemporaryFolder()
    makeLog(folder).record(Event(kind: "degraded"))
    let records = try lines(folder)
    try #require(records.count == 1, "one line was written")
    let line = records[0]
    #expect(line["channel"] is NSNull, "no channel is null")
    #expect(line["mail_id"] is NSNull, "no mail id is null")
  }

  @Test func eventsAppendAndTheFileIsPrivate() throws {
    let folder = TemporaryFolder()
    let log = makeLog(folder)
    log.record(Event(kind: "send"))
    log.record(Event(kind: "conflict"))
    #expect(
      try lines(folder).map { $0["kind"] as? String } == ["send", "conflict"], "both kept in order")
    let mode =
      try FileManager.default.attributesOfItem(atPath: folder.file("state/events.jsonl"))[
        .posixPermissions] as? Int
    #expect(mode == 0o600, "events are private to the owner")
  }

  @Test func aWriteFailureIsReportedAndNeverThrown() {
    let folder = TemporaryFolder()
    folder.write("blocker", "file in the way")
    let complaints = Complaints()
    makeLog(folder, complaints: complaints, path: folder.file("blocker/events.jsonl"))
      .record(Event(kind: "send"))
    #expect(complaints.all.count == 1, "one complaint for the caller to print: \(complaints.all)")
    #expect(complaints.all.first?.contains("events.jsonl") == true, "it names the file")
  }

  @Test(.timeLimit(.minutes(1))) func aPipeAsTheLogIsRefusedWithoutWaiting() {
    let folder = TemporaryFolder()
    #expect(mkfifo(folder.file("events.jsonl"), 0o600) == 0, "a pipe")
    let complaints = Complaints()
    makeLog(folder, complaints: complaints, path: folder.file("events.jsonl"))
      .record(Event(kind: "send"))
    #expect(complaints.all.count == 1, "said, not waited for: \(complaints.all)")
  }
}
