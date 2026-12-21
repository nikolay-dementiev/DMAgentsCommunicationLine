/// The documents `mail-wake` and the notification program hand each other through files.
public struct WaitingAgent: Codable, Equatable, Sendable {
  public var name: String
  public var family: String
  public var count: Int
  public var sinceMs: Int64

  public init(name: String, family: String, count: Int, sinceMs: Int64) {
    self.name = name
    self.family = family
    self.count = count
    self.sinceMs = sinceMs
  }
}

public struct NotifierRequest: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable {
    case post
    /// Ask the person for the permission; only a command with a person at it sends this.
    case ask
  }

  public var version = 1
  public var kind: Kind
  public var createdAtMs: Int64
  public var title: String
  /// The title for a Mac that hides previews: counts, never a name.
  public var countsTitle: String
  public var body: String
  public var id: String
  public var thread: String
  public var agents: [WaitingAgent]

  public init(
    kind: Kind, createdAtMs: Int64, title: String, countsTitle: String, body: String, id: String,
    thread: String, agents: [WaitingAgent]
  ) {
    self.kind = kind
    self.createdAtMs = createdAtMs
    self.title = title
    self.countsTitle = countsTitle
    self.body = body
    self.id = id
    self.thread = thread
    self.agents = agents
  }
}

public enum NotifierOutcome: String, Codable, Sendable {
  case shown
  case permissionNotAsked = "permission_not_asked"
  case permissionDenied = "permission_denied"
  case styleNone = "style_none"
  case quietOnly = "quiet_only"
  case failed
}

/// What the system says about the program's notifications, as last read.
public struct NotificationPermission: Codable, Equatable, Sendable {
  public enum Authorization: String, Codable, Sendable {
    case notDetermined = "not_determined"
    case denied, authorized, provisional
  }
  public enum Style: String, Codable, Sendable { case none, banner, alert }
  public enum Previews: String, Codable, Sendable {
    case always
    case whenUnlocked = "when_unlocked"
    case never
  }

  public var version = 1
  public var authorization: Authorization
  public var style: Style
  public var previews: Previews
  public var readAtMs: Int64

  public init(authorization: Authorization, style: Style, previews: Previews, readAtMs: Int64) {
    self.authorization = authorization
    self.style = style
    self.previews = previews
    self.readAtMs = readAtMs
  }

  /// Whether a notification posted now would be seen on screen.
  public var shows: Bool { authorization == .authorized && style != .none }
}

public struct NotifierResult: Codable, Equatable, Sendable {
  public var version = 1
  public var outcome: NotifierOutcome

  public init(outcome: NotifierOutcome) { self.outcome = outcome }
}

/// Who had waiting mail when the last notice went out: what the window of a click shows.
public struct WaitingSnapshot: Codable, Equatable, Sendable {
  public var version = 1
  public var asOfMs: Int64
  public var agents: [WaitingAgent]

  public init(asOfMs: Int64, agents: [WaitingAgent]) {
    self.asOfMs = asOfMs
    self.agents = agents
  }
}
