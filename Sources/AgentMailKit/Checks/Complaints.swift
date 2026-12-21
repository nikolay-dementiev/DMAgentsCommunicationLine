import Foundation

/// The remarks the channel builders make while a check runs. They are kept as the cause of a
/// refusal or a degraded entry instead of being dropped.
final class Complaints: @unchecked Sendable {
  private let lock = NSLock()
  private var messages: [String] = []

  func add(_ message: String) { lock.withLock { messages.append(message) } }

  var isEmpty: Bool { lock.withLock { messages.isEmpty } }

  var all: [String] { lock.withLock { messages } }

  /// " (first; second)", or an empty string when nothing was said.
  var suffix: String {
    let all = lock.withLock { messages }
    return all.isEmpty ? "" : " (" + all.joined(separator: "; ") + ")"
  }
}
