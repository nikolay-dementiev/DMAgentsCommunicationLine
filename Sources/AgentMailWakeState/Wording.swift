import Foundation

/// What a notice says. Every inserted name goes through `Display.safe`, and every text starts with
/// the news, because a Mac may hide everything but the title.
public struct Wording: Sendable {
  private let timeZone: TimeZone

  public init(timeZone: TimeZone) { self.timeZone = timeZone }

  public func title(for row: AgentRow, reminder: Bool) -> String {
    let name = Display.safe(row.name)
    let count = row.observation.total
    let mails = count == 1 ? "mail" : "mails"
    return Display.safe(
      reminder
        ? "Still waiting: \(name) (\(count) \(mails))" : "\(name) has \(count) unhandled \(mails)",
      limit: Display.titleLimit)
  }

  public func body(for row: AgentRow) -> String {
    let count = row.observation.total
    let tail: String
    if let since = row.busySince {
      tail = "In one turn since \(clock(since)). Check that session: ask it to check mail"
    } else if row.sessionOpen {
      tail = "This session is not woken automatically. In it, ask: check mail"
    } else if let client = row.client {
      let place = row.folder.map { " in \(Display.safe($0))" } ?? ""
      tail = "No open session. Open \(Display.safe(client))\(place) and ask: check mail"
    } else {
      tail = "No open session. Start one for this agent and ask: check mail"
    }
    return Display.safe("\(count) unhandled. \(tail)", limit: Display.bodyLimit)
  }

  public func mergedTitle(count: Int, reminder: Bool) -> String {
    let agents = count == 1 ? "agent" : "agents"
    return reminder
      ? "Still waiting: mail for \(count) \(agents)" : "Mail waits for \(count) \(agents)"
  }

  public func mergedBody(rows: [AgentRow]) -> String {
    let shown = rows.sorted { $0.name < $1.name }.prefix(3)
      .map { "\(Display.safe($0.name)) (\($0.observation.total))" }
    let more = rows.count > 3 ? " and \(rows.count - 3) more" : ""
    return Display.safe(
      shown.joined(separator: ", ") + more + ". Ask in each session: check mail",
      limit: Display.bodyLimit)
  }

  public func minimal(count: Int) -> (title: String, body: String) {
    (
      "Mail waiting for \(count) \(count == 1 ? "agent" : "agents")",
      count == 1 ? "1 agent has unhandled mail" : "\(count) agents have unhandled mail"
    )
  }

  public func held(_ count: Int) -> String {
    count > 0 ? " \(count) held back by the hourly limit." : ""
  }

  private func clock(_ date: Date) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
  }
}
