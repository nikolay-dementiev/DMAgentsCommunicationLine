import AgentMailApplication
import Foundation

/// `events.jsonl`: one JSON object per event, append-only.
public struct JSONLEventLog: EventLog {
  private let path: String
  private let op: String
  private let now: @Sendable () -> Date
  private let complain: @Sendable (String) -> Void

  public init(
    path: String, op: String, now: @escaping @Sendable () -> Date = { Date() },
    complain: @escaping @Sendable (String) -> Void
  ) {
    self.path = path
    self.op = op
    self.now = now
    self.complain = complain
  }

  public func record(_ event: Event) {
    let object: [String: Any] = [
      "v": 1,
      "at_ms": Int((now().timeIntervalSince1970 * 1000).rounded()),
      "op": op,
      "kind": event.kind,
      "channel": event.channel?.rawValue ?? NSNull(),
      "detail": event.detail,
      "mail_id": event.mailID ?? NSNull(),
    ]
    do {
      var line = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
      line.append(UInt8(ascii: "\n"))
      try append(line)
    } catch {
      complain("cannot write \(path): \(error)")
    }
  }

  private struct WriteFailure: Error, CustomStringConvertible {
    let description: String
  }

  /// One `O_APPEND` write of a whole line: concurrent writers never interleave inside a line.
  private func append(_ line: Data) throws {
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let descriptor: Int32
    do {
      descriptor = try NoFollow.open(path, flags: O_WRONLY | O_APPEND | O_CREAT)
    } catch {
      throw WriteFailure(description: "open failed: \(error)")
    }
    defer { close(descriptor) }
    let written = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    guard written == line.count else {
      throw WriteFailure(description: "write failed: errno \(errno)")
    }
  }
}
