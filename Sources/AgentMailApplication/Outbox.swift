import AgentMailDomain

/// What a send still owes each channel. Written before any channel is touched, so a crash between
/// a channel write and the record update is repaired by `resend`.
public struct OutboxRecord: Sendable, Equatable, Codable {
  public enum State: String, Sendable, Codable { case pending, delivered, failed }

  public let mailID: String
  public let to: String
  public let tag: String
  public let subject: String
  public let body: String
  public let route: Mode
  public var results: [String: State]
  public let createdMs: Int64

  public init(
    mailID: String, to: String, tag: String, subject: String, body: String, route: Mode,
    results: [String: State], createdMs: Int64
  ) {
    self.mailID = mailID
    self.to = to
    self.tag = tag
    self.subject = subject
    self.body = body
    self.route = route
    self.results = results
    self.createdMs = createdMs
  }
}

/// Durable store of send records, keyed by Mail-Id.
public protocol Outbox: Sendable {
  func save(_ record: OutboxRecord) throws
  func load(mailID: String) throws -> OutboxRecord?
}

/// The current time, injected so tests do not depend on the wall clock.
public protocol WallClock: Sendable {
  func nowMs() -> Int64
}
