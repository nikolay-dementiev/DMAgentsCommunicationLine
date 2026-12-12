import AgentMailApplication
import AgentMailDomain
import Foundation

/// `channel-state.json`: which channels are marked degraded and whether their wake was delivered.
public struct JSONChannelStateStore: ChannelStateStore {
  public struct Failure: Error, CustomStringConvertible {
    public let description: String
  }

  private struct Entry: Codable, Equatable {
    let degradedSinceMs: Int64
    let wakeReported: Bool
    let lastProbeMs: Int64?
    let reason: String

    enum CodingKeys: String, CodingKey {
      case degradedSinceMs = "degraded_since_ms"
      case wakeReported = "wake_reported"
      case lastProbeMs = "last_probe_ms"
      case reason
    }
  }

  private struct Document: Codable {
    var v: Int
    var channels: [String: Entry]
  }

  private let path: String
  private let complain: @Sendable (String) -> Void

  public init(path: String, complain: @escaping @Sendable (String) -> Void = { _ in }) {
    self.path = path
    self.complain = complain
  }

  public func health(of channel: ChannelID) throws -> ChannelHealth? {
    guard let entry = try load().channels[channel.rawValue] else { return nil }
    return ChannelHealth(
      degradedSinceMs: entry.degradedSinceMs, wakeReported: entry.wakeReported,
      lastProbeMs: entry.lastProbeMs, reason: entry.reason)
  }

  public func set(_ health: ChannelHealth?, for channel: ChannelID) throws {
    var document = try load()
    document.channels[channel.rawValue] = health.map {
      Entry(
        degradedSinceMs: $0.degradedSinceMs, wakeReported: $0.wakeReported,
        lastProbeMs: $0.lastProbeMs, reason: $0.reason)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try AtomicFile.replace(path: path, with: try encoder.encode(document))
  }

  /// A file that cannot be decoded holds no usable mark: it is reported and the next write
  /// replaces it, so one damaged file cannot stop every later wait.
  private func load() throws -> Document {
    let empty = Document(v: 1, channels: [:])
    guard try NoFollow.exists(path) else { return empty }
    let data = try NoFollow.readData(path)
    do {
      let document = try JSONDecoder().decode(Document.self, from: data)
      if document.v == 1 { return document }
      complain("\(path): unknown version \(document.v); the file is replaced on the next write")
    } catch {
      complain("\(path) is damaged (\(error)); the file is replaced on the next write")
    }
    return empty
  }
}
