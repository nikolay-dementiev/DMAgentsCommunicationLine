import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import AgentMailTestSupport
import Foundation
import Testing

private let mailID = "22222222-2222-4222-8222-222222222222"

private func record(results: [String: OutboxRecord.State] = ["file": .pending]) -> OutboxRecord {
  OutboxRecord(
    mailID: mailID, to: "bob", tag: "INFO", subject: "Sub", body: "line\n\nend ", route: .dual,
    results: results, createdMs: 42)
}

@Suite struct JSONOutboxTests {
  @Test func aSavedRecordLoadsBackIdentically() throws {
    let folder = TemporaryFolder()
    let outbox = JSONOutbox(directory: folder.file("state/outbox"))
    try outbox.save(record())
    #expect(try outbox.load(mailID: mailID) == record(), "round trip keeps every field")
  }

  @Test func theFileIsPrivateAndNamedByMailID() throws {
    let folder = TemporaryFolder()
    try JSONOutbox(directory: folder.file("o")).save(record())
    let attributes = try FileManager.default.attributesOfItem(
      atPath: folder.file("o/\(mailID).json"))
    #expect(
      (attributes[.posixPermissions] as? Int) == 0o600, "the body is private to the owner")
  }

  @Test func theDocumentUsesTheDocumentedKeys() throws {
    let folder = TemporaryFolder()
    try JSONOutbox(directory: folder.file("o")).save(
      record(results: ["file": .delivered, "commline": .failed]))
    let data = try Data(contentsOf: URL(fileURLWithPath: folder.file("o/\(mailID).json")))
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(
      Set(object.keys) == [
        "v", "mail_id", "to", "tag", "subject", "body", "route", "results", "created_ms",
      ],
      "the keys are the documented ones: \(object.keys.sorted())")
    #expect(object["v"] as? Int == 1, "version 1")
    #expect(
      (object["results"] as? [String: String]) == ["file": "delivered", "commline": "failed"],
      "states are spelled out")
  }

  @Test func aMissingRecordIsNil() throws {
    let folder = TemporaryFolder()
    #expect(
      try JSONOutbox(directory: folder.file("o")).load(mailID: mailID) == nil, "no file, no record")
  }

  @Test func aCorruptRecordIsAnErrorNotNil() throws {
    let folder = TemporaryFolder()
    folder.write("o/\(mailID).json", "{not json")
    #expect(throws: (any Error).self, "a damaged record must not look like a missing one") {
      _ = try JSONOutbox(directory: folder.file("o")).load(mailID: mailID)
    }
  }

  @Test func aMailIDThatIsNotAUUIDIsRefusedSoNoPathEscapes() throws {
    let folder = TemporaryFolder()
    let outbox = JSONOutbox(directory: folder.file("o"))
    #expect(throws: (any Error).self, "path separators are refused") {
      _ = try outbox.load(mailID: "../../etc/passwd")
    }
  }

  @Test func saversWritingTheSameRecordAtTheSameTimeAllSucceed() async {
    let folder = TemporaryFolder()
    let outbox = JSONOutbox(directory: folder.file("o"))
    let failures = Counter()
    let saved = record()
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<32 {
        group.addTask {
          do { try await OffPool.run { try outbox.save(saved) } } catch {
            failures.add("\(error)")
          }
        }
      }
    }
    #expect(failures.all.isEmpty, "a shared temporary name must not make writers collide")
  }
}

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []
  var all: [String] { lock.withLock { lines } }
  func add(_ line: String) { lock.withLock { lines.append(line) } }
}
