import AgentMailDomain

/// A message the facade sends. The Mail-Id is chosen once and kept for every copy and resend.
public struct OutgoingMail: Sendable, Equatable {
  public let mailID: String
  public let tag: String
  public let subject: String
  public let body: String
  /// The mode the recipient receives on; written into the file entry as `route=<mode>`.
  public let route: Mode

  public init(mailID: String, tag: String, subject: String, body: String, route: Mode) {
    self.mailID = mailID
    self.tag = tag
    self.subject = subject
    self.body = body
    self.route = route
  }
}

public enum DeliveryResult: Sendable, Equatable {
  case delivered
  /// The channel already held this Mail-Id; nothing was written.
  case alreadyThere
}

public enum ChannelError: Error, Equatable, CustomStringConvertible {
  /// The mail itself cannot be written on this channel (not a channel fault).
  case refused(String)
  case unavailable(String)

  public var description: String {
    switch self {
    case .refused(let reason), .unavailable(let reason): return reason
    }
  }
}

/// One transport. Implementations: the file mailbox and commline.
public protocol Channel: Sendable {
  var id: ChannelID { get }
  func deliver(_ mail: OutgoingMail, to peer: Peer) async throws -> DeliveryResult
  /// Copies still unacknowledged on this channel, oldest first, bodies not read.
  func pending() async throws -> [ChannelCopy]
  func readCopy(_ copy: ChannelCopy) async throws -> ChannelCopy
  /// Acknowledges every pending copy whose key is handled. Returns the keys it acknowledged.
  func acknowledge(handled: LedgerSnapshot) async throws -> [ItemKey]
  func probe() async throws
}
