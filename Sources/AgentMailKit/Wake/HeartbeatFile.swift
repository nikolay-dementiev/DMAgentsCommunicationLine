import AgentMailAdapters
import AgentMailWakeState
import Foundation

/// The file in which `mail-wake` says it is alive and looking at mail. `mail-status` reads it to
/// know whether a notification can reach the person at all.
public struct HeartbeatFile: Sendable {
  public enum State: Equatable, Sendable {
    case fresh
    case stale
    case absent
    /// Present but not trusted or not understood: counted as not alive.
    case unreadable
  }

  private struct Document: Codable {
    var version: Int
    var atMs: Int

    enum CodingKeys: String, CodingKey {
      case version
      case atMs = "at_ms"
    }
  }

  public let path: String
  private let callerID: UInt32
  private static let maxBytes = 1_024

  public init(path: String, callerID: UInt32 = getuid()) {
    self.path = path
    self.callerID = callerID
  }

  public func write(at time: Date) throws {
    let document = Document(version: 1, atMs: Int((time.timeIntervalSince1970 * 1000).rounded()))
    try AtomicFile.replace(path: path, with: JSONEncoder().encode(document))
  }

  public func state(now: Date) -> State {
    do {
      guard try NoFollow.exists(path) else { return .absent }
      try FileTrust.check(path: path, kind: .regularFile, label: "heartbeat", callerID: callerID)
      var info = stat()
      guard lstat(path, &info) == 0, info.st_size <= Self.maxBytes else { return .unreadable }
      let document = try JSONDecoder().decode(Document.self, from: NoFollow.readData(path))
      guard document.version == 1 else { return .unreadable }
      let written = Date(timeIntervalSince1970: Double(document.atMs) / 1000)
      let age = now.timeIntervalSince(written)
      let limit = WakeLimits.listInterval * Double(WakeLimits.heartbeatIntervals)
      return age >= 0 && age < limit ? .fresh : .stale
    } catch {
      return .unreadable
    }
  }
}
