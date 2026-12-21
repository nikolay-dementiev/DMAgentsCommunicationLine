import Foundation

/// How much the notification says. The agent's name, the counts and a project folder show on a
/// lock screen and stay in the history; sender, subject and text never do, whatever this is.
public enum NotificationDetail: String, Codable, Sendable {
  case names
  case minimal
}

/// One agent as a tick saw it, with what the text of a notice about it needs.
public struct AgentRow: Equatable, Sendable {
  public var key: String
  public var name: String
  public var family: String
  public var client: String?
  public var folder: String?
  public var sessionOpen: Bool
  /// When the open hooked turn that is taken as ended began, if there is one.
  public var busySince: Date?
  public var observation: AgentObservation

  public init(
    key: String, name: String, family: String, client: String?, folder: String?, sessionOpen: Bool,
    busySince: Date?, observation: AgentObservation
  ) {
    self.key = key
    self.name = name
    self.family = family
    self.client = client
    self.folder = folder
    self.sessionOpen = sessionOpen
    self.busySince = busySince
    self.observation = observation
  }
}

public struct WakeNotice: Equatable, Sendable {
  public var title: String
  /// The title for a Mac that hides previews: counts, never a name.
  public var countsTitle: String
  public var body: String
  public var keys: [String]
  /// A later notice with the same id replaces the earlier one.
  public var id: String
  /// Everyone whose mail nothing delivers, for the window a click opens.
  public var waiting: [WaitingRow] = []

  public init(
    title: String, countsTitle: String, body: String, keys: [String], id: String
  ) {
    self.title = title
    self.countsTitle = countsTitle
    self.body = body
    self.keys = keys
    self.id = id
  }
}

/// One agent with mail that waits, and since when.
public struct WaitingRow: Equatable, Sendable {
  public var name: String
  public var family: String
  public var count: Int
  public var since: Date

  public init(name: String, family: String, count: Int, since: Date) {
    self.name = name
    self.family = family
    self.count = count
    self.since = since
  }
}

/// Everything `mail-wake` keeps between ticks: counts and times, nothing that was in a message.
public struct WakeState: Equatable, Codable, Sendable {
  public var version = 1
  public var agents: [String: AgentState] = [:]
  /// When the notifications of the last hour were shown.
  public var notificationTimes: [Date] = []
  /// How many agents the last tick held back because the hourly limit was full.
  public var heldBack = 0
  public var lastTick: Date?
  /// Sources that are failing now, by name, with the start of the episode.
  public var failures: [String: SourceFailure] = [:]
  /// Since when everything has been paused, as far as this program has seen; a week of it is told
  /// to the person, then again every week.
  public var pausedAllSince: Date?
  /// What the last tick watched, for `mail-wake status`.
  public var watch = WatchSummary()
  /// The last notification the system would not show, until one is shown again.
  public var notifier: NotifierFailure?

  public init() {}
}

/// A notification that could not be shown: a fixed category and the time of the attempt.
public struct NotifierFailure: Equatable, Codable, Sendable {
  public var category: String
  public var at: Date
  /// How many attempts in a row ended this way; nil in a state written before it was counted.
  public var times: Int?

  public init(category: String, at: Date, times: Int = 1) {
    self.category = category
    self.at = at
    self.times = times
  }
}

/// How many agents the last tick watched, and why anything is not watched. Counts and the names
/// of the person's own set-up only.
public struct WatchSummary: Equatable, Codable, Sendable {
  public var agents = 0
  public var commline = 0
  public var file = 0
  public var families: [String: Int] = [:]
  /// What is not watched, and why.
  public var reasons: [String] = []
  /// Sources that answered badly this tick: they are problems, not reasons.
  public var problems: [String] = []

  public init() {}

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    agents = try values.decode(Int.self, forKey: .agents)
    commline = try values.decode(Int.self, forKey: .commline)
    file = try values.decode(Int.self, forKey: .file)
    families = try values.decode([String: Int].self, forKey: .families)
    reasons = try values.decode([String].self, forKey: .reasons)
    // Absent in a state file written before the field existed: that file is still understood.
    problems = try values.decodeIfPresent([String].self, forKey: .problems) ?? []
  }
}

/// One run of failures of one source. The person is told once per episode; a source that worked
/// again and fails anew starts another.
public struct SourceFailure: Equatable, Codable, Sendable {
  public var since: Date
  public var told = false

  public init(since: Date) { self.since = since }
}
