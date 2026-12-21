import AgentMailApplication
import AgentMailDomain
import Foundation

/// `ledger.jsonl`: one JSON object per line, append-only, only handled keys.
public struct JSONLLedger: Ledger {
  public struct Failure: Error, CustomStringConvertible {
    public let description: String
  }

  private let path: String
  private let lockPath: String
  private let lockTimeout: TimeInterval
  private let now: @Sendable () -> Date

  public init(
    path: String, lockPath: String, lockTimeout: TimeInterval = 5,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.path = path
    self.lockPath = lockPath
    self.lockTimeout = lockTimeout
    self.now = now
  }

  public func snapshot() -> LedgerSnapshot {
    let data: Data
    do {
      guard try NoFollow.exists(path) else { return .empty }
      data = try NoFollow.readData(path)
    } catch {
      return LedgerSnapshot(handled: [], unreadableReason: "ledger unreadable: \(error)")
    }
    var handled = Set<String>()
    var handledFrom = Set<String>()
    var unreadable = 0
    var lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
    // Every line this writer produces ends in a newline, so text after the last one is torn.
    if let tail = lines.popLast(), !tail.isEmpty { unreadable += 1 }
    for line in lines where !line.isEmpty {
      guard let object = try? JSONSerialization.jsonObject(with: Data(line)),
        let entry = object as? [String: Any], entry["v"] as? Int == 1,
        let key = entry["key"] as? String, !key.isEmpty
      else {
        unreadable += 1
        continue
      }
      if let sender = entry["from"] as? String {
        handledFrom.insert(LedgerSnapshot.bound(key, sender: sender))
      } else {
        handled.insert(key)
      }
    }
    return LedgerSnapshot(handled: handled, handledFrom: handledFrom, unreadableLines: unreadable)
  }

  public func markHandled(_ key: ItemKey) throws {
    var record: [String: Any] = [
      "v": 1, "key": key.ledgerValue, "at_ms": Int(now().timeIntervalSince1970 * 1000),
    ]
    record["from"] = key.sender
    var line = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
    line.append(UInt8(ascii: "\n"))
    try FlockLock.withLock(at: lockPath, timeout: lockTimeout) {
      try append(line)
    }
  }

  private func append(_ line: Data) throws {
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let descriptor: Int32
    do {
      descriptor = try NoFollow.open(path, flags: O_RDWR | O_APPEND | O_CREAT)
    } catch {
      throw Failure(description: "cannot open ledger: \(error)")
    }
    defer { close(descriptor) }
    // A crash can leave a last line without its newline; the new record must not be fused to it.
    var record = line
    let size = lseek(descriptor, 0, SEEK_END)
    if size > 0 {
      var last: UInt8 = 0
      guard pread(descriptor, &last, 1, size - 1) == 1 else {
        throw Failure(description: "cannot read the ledger tail: errno \(errno)")
      }
      if last != UInt8(ascii: "\n") { record.insert(UInt8(ascii: "\n"), at: 0) }
    }
    let written = record.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    guard written == record.count else {
      throw Failure(description: "ledger write failed: errno \(errno)")
    }
    guard fsync(descriptor) == 0 else {
      throw Failure(description: "ledger fsync failed: errno \(errno)")
    }
  }
}
