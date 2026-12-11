/// A channel (or the ledger or the settings) that could not be used fully during one call.
public struct Degradation: Sendable, Equatable {
  /// `nil` for a part that is not a channel: the ledger, the settings.
  public let channel: ChannelID?
  public let reason: String

  public init(channel: ChannelID?, reason: String) {
    self.channel = channel
    self.reason = reason
  }
}
