import AgentMailAdapters
import AgentMailApplication
import CryptoKit
import Foundation

/// `flips.log`: one JSON line per attempt to change what mail does, whether it was done, refused
/// or failed. It never holds a token, a token path or a message body.
public struct FlipsLog: Sendable {
  private let directory: String
  private let clock: any WallClock

  public init(directory: String, clock: any WallClock) {
    self.directory = directory
    self.clock = clock
  }

  public func append(
    _ entry: FlipEntry, result: String, failure: KitFailure?, before: Data, after: Data
  ) throws {
    let line: [String: Any] = [
      "v": 1, "at_ms": Int(clock.nowMs()), "tool": entry.tool, "from": entry.from,
      "to": entry.to, "result": result, "master_sha256_before": Self.sha256(before),
      "master_sha256_after": Self.sha256(after),
      "agent": entry.agent ?? NSNull(), "family": entry.family ?? NSNull(),
      "code": failure?.code ?? NSNull(),
      "detail": (failure?.message ?? "").replacingOccurrences(of: "\n", with: " "),
    ]
    var data = try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])
    data.append(UInt8(ascii: "\n"))
    do {
      try FlockLock.withLock(at: "\(directory)/flips.lock") {
        let descriptor = try NoFollow.open(
          "\(directory)/flips.log", flags: O_WRONLY | O_APPEND | O_CREAT)
        defer { close(descriptor) }
        let count = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        guard count == data.count else {
          throw KitFailure(code: "log_failed", message: "flips.log write failed (errno \(errno))")
        }
      }
    } catch let failure as KitFailure {
      throw failure
    } catch {
      throw KitFailure(code: "log_failed", message: "\(error)")
    }
  }

  /// Appends a line and returns a warning instead of throwing: used where the outcome is already
  /// decided and a missing log line must be reported, not turned into a failure.
  public func tryAppend(
    _ entry: FlipEntry, result: String, failure: KitFailure?, before: Data, after: Data
  ) -> String? {
    do {
      try append(entry, result: result, failure: failure, before: before, after: after)
      return nil
    } catch {
      return "flips.log was not written: \(error)"
    }
  }

  static func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
