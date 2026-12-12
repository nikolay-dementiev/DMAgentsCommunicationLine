import AgentMailApplication
import AgentMailDomain
import Foundation

/// What an operation prints. `stderr` carries degraded lines in text mode and the error document
/// in JSON mode; `stdout` carries the result.
public struct Rendered: Equatable, Sendable {
  public var stdout: String
  public var stderr: String

  public init(stdout: String = "", stderr: String = "") {
    self.stdout = stdout
    self.stderr = stderr
  }
}

public struct ChannelStatus: Equatable, Sendable {
  public let id: ChannelID
  public let healthy: Bool
  public let detail: String?
  public let unhandled: Int

  public init(id: ChannelID, healthy: Bool, detail: String?, unhandled: Int) {
    self.id = id
    self.healthy = healthy
    self.detail = detail
    self.unhandled = unhandled
  }
}

public struct StatusView: Equatable, Sendable {
  public let agent: String
  public let family: String
  public let mode: Mode
  public let settingsSource: String
  public let fallbackReason: String?
  public let channels: [ChannelStatus]
  public let waiterRunning: Bool
  public let ledgerUnreadableLines: Int
  public let degraded: [Degradation]

  public init(
    agent: String, family: String, mode: Mode, settingsSource: String, fallbackReason: String?,
    channels: [ChannelStatus], waiterRunning: Bool, ledgerUnreadableLines: Int,
    degraded: [Degradation]
  ) {
    self.agent = agent
    self.family = family
    self.mode = mode
    self.settingsSource = settingsSource
    self.fallbackReason = fallbackReason
    self.channels = channels
    self.waiterRunning = waiterRunning
    self.ledgerUnreadableLines = ledgerUnreadableLines
    self.degraded = degraded
  }
}

public enum Renderers {
  // MARK: - send

  public static func send(
    mailID: String, to: String, route: Mode, report: SendReport,
    degraded: [Degradation] = [], json: Bool
  ) -> Rendered {
    if json {
      let results = report.results.map { result -> [String: Any] in
        let (word, detail) = outcomeWords(result.outcome)
        return [
          "channel": result.channel.rawValue, "role": result.role.rawValue, "outcome": word,
          "detail": detail,
        ]
      }
      return document([
        "mail_id": mailID, "to": to, "route": route.rawValue, "outcome": report.outcome.rawValue,
        "results": results, "degraded": degradedJSON(degraded),
      ])
    }
    var text = "sent \(mailID) to \(to) route \(route.rawValue)\n"
    for result in report.results {
      let name = result.channel.rawValue
      let suffix = result.role == .failover ? " (failover)" : ""
      switch result.outcome {
      case .delivered: text += "  \(name) delivered\(suffix)\n"
      case .alreadyThere: text += "  \(name) already there\(suffix)\n"
      case .failed(let reason): text += "  \(name) failed: \(reason)\n"
      case .skipped(let reason): text += "  \(name) skipped: \(reason)\n"
      }
    }
    return Rendered(stdout: text)
  }

  private static func outcomeWords(_ outcome: ChannelResult.Outcome) -> (String, String) {
    switch outcome {
    case .delivered: return ("delivered", "")
    case .alreadyThere: return ("already_there", "")
    case .failed(let reason): return ("failed", reason)
    case .skipped(let reason): return ("skipped", reason)
    }
  }

  // MARK: - inbox

  public static func inbox(_ report: InboxReport, json: Bool) -> Rendered {
    if json {
      let items = report.items.map { item -> [String: Any] in
        [
          "key": item.key.value, "mail_id": item.key.isPositional ? NSNull() : item.key.value,
          "from": item.primary.from, "tag": item.primary.tag, "subject": item.primary.subject,
          "channels": item.channels.map(\.rawValue), "verified": item.verified,
          "conflict": item.conflict, "unparsed": item.unparsed, "received_ms": item.receivedMs,
        ]
      }
      return document(["items": items, "degraded": degradedJSON(report.degraded)])
    }
    var text = ""
    for item in report.items {
      var flags: [String] = []
      if item.conflict { flags.append("conflict") }
      if item.unparsed { flags.append("unparsed") }
      let fields = [
        item.key.value, item.primary.from, item.primary.tag, item.primary.subject,
        item.channels.map(\.rawValue).joined(separator: ","), item.verified ? "yes" : "no",
        flags.isEmpty ? "-" : flags.joined(separator: ","),
      ]
      text += fields.joined(separator: "\t") + "\n"
    }
    return Rendered(stdout: text, stderr: degradedLines(report.degraded))
  }

  // MARK: - read

  public static func read(_ report: ReadReport, json: Bool) -> Rendered {
    let item = report.item
    if json {
      let copies = item.copies.map { copy -> [String: Any] in
        [
          "channel": copy.channel.rawValue, "from": copy.from, "tag": copy.tag,
          "subject": copy.subject, "body": copy.body ?? NSNull(),
          "verified": copy.channel == .commline,
        ]
      }
      return document([
        "key": item.key.value, "mail_id": item.key.isPositional ? NSNull() : item.key.value,
        "conflict": item.conflict, "copies": copies, "degraded": degradedJSON(report.degraded),
      ])
    }
    var text = "Key: \(item.key.value)\nFrom: \(item.primary.from)\nTag: \(item.primary.tag)\n"
    text += "Subject: \(item.primary.subject)\n"
    text += "Channels: \(item.channels.map(\.rawValue).joined(separator: ", "))\n"
    text += "Verified: \(item.verified ? "yes" : "no")\n\n"
    if item.conflict {
      text += "warning: copies differ\n"
      for copy in item.copies {
        text += "--- copy on \(copy.channel.rawValue) ---\n\(line(copy.body ?? ""))"
      }
    } else {
      text += line(item.copies.compactMap(\.body).first ?? "")
    }
    return Rendered(stdout: text, stderr: degradedLines(report.degraded))
  }

  // MARK: - ack

  public static func ack(_ report: AckReport, json: Bool) -> Rendered {
    struct Copy {
      let channel: ChannelID
      let detail: String?
    }
    var copies: [Copy] = report.acknowledged.map { Copy(channel: $0, detail: nil) }
    copies += report.degraded.compactMap { entry in
      entry.channel.map { Copy(channel: $0, detail: entry.reason) }
    }
    copies.sort { ($0.channel == .file ? 0 : 1) < ($1.channel == .file ? 0 : 1) }
    if json {
      let list = copies.map { copy -> [String: Any] in
        [
          "channel": copy.channel.rawValue, "outcome": copy.detail == nil ? "ok" : "failed",
          "detail": copy.detail ?? "",
        ]
      }
      return document([
        "key": report.key.value, "ledger": report.alreadyHandled ? "already" : "recorded",
        "copies": list, "degraded": degradedJSON(report.degraded),
      ])
    }
    var text = "acknowledged \(report.key.value)\n"
    for copy in copies {
      if let detail = copy.detail {
        text += "  \(copy.channel.rawValue) failed: \(detail) (retried on the next call)\n"
      } else {
        text += "  \(copy.channel.rawValue) ok\n"
      }
    }
    return Rendered(stdout: text)
  }

  // MARK: - status

  public static func status(_ view: StatusView, json: Bool) -> Rendered {
    if json {
      let channels = view.channels.map { channel -> [String: Any] in
        [
          "id": channel.id.rawValue, "health": channel.healthy ? "ok" : "degraded",
          "detail": channel.detail ?? NSNull(), "unhandled": channel.unhandled,
        ]
      }
      let settings: [String: Any] = [
        "source": view.settingsSource, "fallback_reason": view.fallbackReason ?? NSNull(),
      ]
      return document([
        "agent": view.agent, "family": view.family, "mode": view.mode.rawValue,
        "settings": settings,
        "channels": channels, "waiter": ["running": view.waiterRunning],
        "ledger": ["unreadable_lines": view.ledgerUnreadableLines],
        "degraded": degradedJSON(view.degraded),
      ])
    }
    var text = "agent \(view.agent) family \(view.family) mode \(view.mode.rawValue)"
    text += " settings \(view.settingsSource)"
    if let reason = view.fallbackReason { text += " \(reason)" }
    text += "\n"
    for channel in view.channels {
      text += "channel \(channel.id.rawValue) \(channel.healthy ? "ok" : "degraded")"
      text += " unhandled \(channel.unhandled)"
      if let detail = channel.detail { text += " \(detail)" }
      text += "\n"
    }
    text += "waiter \(view.waiterRunning ? "running" : "not running")\n"
    text +=
      view.ledgerUnreadableLines == 0
      ? "ledger ok\n" : "ledger \(view.ledgerUnreadableLines) unreadable lines\n"
    return Rendered(stdout: text, stderr: degradedLines(view.degraded))
  }

  // MARK: - wait

  public static func wait(
    _ outcome: WaitOutcome, agent: String, json: Bool, degraded: [Degradation] = []
  ) -> Rendered {
    switch outcome {
    case .mail(let item):
      if json {
        return document([
          "outcome": "mail", "key": item.key.value, "channel": NSNull(),
          "detail": item.primary.subject, "degraded": degradedJSON(degraded),
        ])
      }
      return Rendered(
        stdout:
          "MAIL for \(agent): \(item.key.value) from \(item.primary.from): \(item.primary.subject)\n"
      )
    case .channelFailure(let channel, let reason):
      if json {
        return document([
          "outcome": "channel_failure", "key": NSNull(), "channel": channel.rawValue,
          "detail": reason, "degraded": degradedJSON(degraded),
        ])
      }
      return Rendered(stdout: "CHANNEL \(channel.rawValue) failed: \(reason)\n")
    case .alreadyWaiting:
      let detail = "another waiter of this agent is running"
      if json {
        return document([
          "outcome": "already_waiting", "key": NSNull(), "channel": NSNull(), "detail": detail,
          "degraded": degradedJSON(degraded),
        ])
      }
      return Rendered(stderr: "agent-mail: \(detail)\n")
    }
  }

  // MARK: - failure

  public static func failure(code: String, message: String, json: Bool) -> Rendered {
    guard json else { return Rendered(stderr: "agent-mail: \(message)\n") }
    let body: [String: Any] = ["error": ["code": code, "message": message]]
    return Rendered(stderr: encode(body))
  }

  // MARK: - Shared

  private static func degradedLines(_ degraded: [Degradation]) -> String {
    degraded.map { entry in
      if let channel = entry.channel {
        return "agent-mail: degraded: \(channel.rawValue): \(entry.reason)\n"
      }
      return "agent-mail: degraded: \(entry.reason)\n"
    }.joined()
  }

  private static func degradedJSON(_ degraded: [Degradation]) -> [[String: Any]] {
    degraded.map { ["channel": $0.channel?.rawValue ?? NSNull(), "reason": $0.reason] }
  }

  private static func line(_ body: String) -> String {
    body.hasSuffix("\n") ? body : body + "\n"
  }

  private static func document(_ fields: [String: Any]) -> Rendered {
    var all = fields
    all["version"] = 1
    return Rendered(stdout: encode(all))
  }

  private static func encode(_ object: [String: Any]) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
      let text = String(data: data, encoding: .utf8)
    else {
      return "{\"error\":{\"code\":\"internal\",\"message\":\"cannot encode the document\"}}\n"
    }
    return text + "\n"
  }
}
