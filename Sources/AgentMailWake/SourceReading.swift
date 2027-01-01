import AgentMailWakeState
import Foundation

/// One agent as one source saw it. The count is a number; no text of a message is ever read into
/// a row.
public struct SourceRow: Equatable, Sendable {
  /// The principal id of an agent with a commline channel, else `family/name`.
  public let key: String
  public let name: String
  public let family: String
  /// `commline` or `file`: the places a count can come from, noticed one by one.
  public let source: String
  public let pending: Int
  public let delivery: Delivery
  public let client: String?
  public let sessionOpen: Bool
  public let busySince: Date?
  /// The program that wakes sessions is about to start one for this agent.
  public var starting = false

  public init(
    key: String, name: String, family: String, source: String, pending: Int, delivery: Delivery,
    client: String?, sessionOpen: Bool, busySince: Date?
  ) {
    self.key = key
    self.name = name
    self.family = family
    self.source = source
    self.pending = pending
    self.delivery = delivery
    self.client = client
    self.sessionOpen = sessionOpen
    self.busySince = busySince
  }
}

/// Why a source could not be read. `category` is a short fixed word; nothing a message said is in
/// it, and `detail` is only ever a name of the person's own set-up.
public struct SourceProblem: Equatable, Sendable {
  public let source: String
  public let category: String
  public let detail: String

  public init(source: String, category: String, detail: String) {
    self.source = source
    self.category = category
    self.detail = detail
  }
}

public struct SourceReading: Equatable, Sendable {
  public var rows: [SourceRow] = []
  public var problems: [SourceProblem] = []
  /// What was not learned and changes no decision.
  public var notes: [String] = []

  public init(rows: [SourceRow] = [], problems: [SourceProblem] = []) {
    self.rows = rows
    self.problems = problems
  }
}

/// Something that can be asked, once per tick, what mail waits.
public protocol RowSource: Sendable {
  func read() async -> SourceReading
}
