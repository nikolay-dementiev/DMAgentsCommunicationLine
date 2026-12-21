import AgentMailNotifierExchange
import AgentMailWakeState
import Foundation

/// The texts of the window a click opens. It holds names, counts and times, never a subject.
public struct WindowModel: Equatable, Sendable {
  public struct Row: Equatable, Sendable {
    public var name: String
    public var family: String
    public var count: String
    public var since: String
    public var spoken: String { "\(name), \(family), \(count), \(since)" }
  }

  public static let rowLimit = 50

  public let title = "Mail waiting"
  public let empty = "No mail is waiting."
  public let rows: [Row]
  public let advice: String
  public let asOf: String

  public init(snapshot: WaitingSnapshot?, timeZone: TimeZone) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    func clock(_ milliseconds: Int64) -> String {
      let parts = calendar.dateComponents(
        [.hour, .minute], from: Date(timeIntervalSince1970: Double(milliseconds) / 1000))
      return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
    rows = (snapshot?.agents ?? []).prefix(Self.rowLimit).map { agent in
      Row(
        name: Display.safe(agent.name), family: "family \(Display.safe(agent.family))",
        count: "\(agent.count) \(agent.count == 1 ? "mail" : "mails")",
        since: "since \(clock(agent.sinceMs))")
    }
    advice = rows.isEmpty ? "" : "Ask each session: check mail"
    asOf = snapshot.map { "as of \(clock($0.asOfMs))" } ?? ""
  }
}
