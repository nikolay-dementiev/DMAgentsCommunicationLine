import CommunicationLineWire

/// The channel a new agent should get, and why.
public struct ChannelFinding: Equatable, Sendable {
  public enum Recommendation: String, Sendable {
    case commline, file, keep, unknown
  }

  public let recommended: Recommendation
  public let reason: String
}

extension DiscoveryReport {
  public var channel: ChannelFinding { ChannelFinding(recommended: .unknown, reason: "") }

  /// The `discover` document, version 1. Every field is always there; what does not apply is null.
  public var jsonValue: WireValue { .object([:]) }
}
