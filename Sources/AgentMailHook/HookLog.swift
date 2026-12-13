import AgentMailAdapters
import AgentMailApplication
import Foundation

/// Why a turn was not forced, in an `events.jsonl`: one line per cause and hour.
public struct HookLog: Sendable {
  private static let window = 3600.0
  private static let tail = 65_536

  private let path: String
  private let now: @Sendable () -> Date
  private let complain: @Sendable (String) -> Void

  public init(
    path: String, now: @escaping @Sendable () -> Date = { Date() },
    complain: @escaping @Sendable (String) -> Void
  ) {
    self.path = path
    self.now = now
    self.complain = complain
  }

  public func record(_ detail: String) {
    guard !wasRecorded(detail) else { return }
    JSONLEventLog(path: path, op: "hook", now: now, complain: complain)
      .record(Event(kind: "hook_skipped", detail: detail))
  }

  /// Looks at the end of the log only. What cannot be read counts as not recorded, and the write
  /// that follows says what is wrong with the file.
  private func wasRecorded(_ detail: String) -> Bool {
    let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    guard descriptor >= 0 else { return false }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
    var buffer = [UInt8](repeating: 0, count: Self.tail)
    let count = pread(descriptor, &buffer, Self.tail, max(0, info.st_size - off_t(Self.tail)))
    guard count > 0 else { return false }
    let since = (now().timeIntervalSince1970 - Self.window) * 1000
    return buffer[0..<count].split(separator: UInt8(ascii: "\n")).contains { line in
      do {
        let object = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]
        return object?["op"] as? String == "hook" && object?["detail"] as? String == detail
          && (object?["at_ms"] as? Double ?? 0) > since
      } catch {
        // A line that does not parse, such as the first one of the tail, records nothing.
        return false
      }
    }
  }
}
