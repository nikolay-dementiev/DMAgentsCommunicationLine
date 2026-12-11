import AgentMailDomain

/// One line of the event log.
public struct Event: Sendable, Equatable {
  public let kind: String
  public let channel: ChannelID?
  public let detail: String
  public let mailID: String?

  public init(kind: String, channel: ChannelID? = nil, detail: String = "", mailID: String? = nil) {
    self.kind = kind
    self.channel = channel
    self.detail = detail
    self.mailID = mailID
  }
}

/// Where events go. A failure to record is reported by the implementation and never thrown.
public protocol EventLog: Sendable {
  func record(_ event: Event)
}
