import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineWire
import Foundation

extension RequestDispatcher {
  func performAgent(
    _ operation: Operation, token: CredentialToken, arguments: Arguments,
    cancellation: WaitCancellation? = nil
  ) throws -> WireValue {
    switch operation {
    case .send:
      let recipients = try arguments.strings("to").map { PrincipalID($0) }
      let sent = try messages.send(
        token: token, to: recipients, subject: try arguments.string("subject"),
        body: try arguments.string("body"), mailID: try arguments.optionalString("mail_id"))
      return WireMapping.sent(sent)
    case .inbox:
      let cursor = try arguments.optionalInteger("after").map { InboxCursor(sequence: $0) }
      return WireMapping.inboxPage(try messages.inbox(token: token, after: cursor))
    case .read:
      let id = MessageID(try arguments.string("id"))
      return WireMapping.message(try messages.read(token: token, messageID: id))
    case .acknowledge:
      try messages.acknowledge(token: token, messageID: MessageID(try arguments.string("id")))
      return .object([:])
    case .presenceReport:
      try presence.report(try Self.sessionReport(arguments), token: token)
      return .object([:])
    case .wait:
      let seconds = try arguments.optionalInteger("timeout")
      if let seconds, seconds < 0 { throw RequestError.badRequest("timeout must not be negative") }
      let result = try messages.wait(
        token: token, timeout: seconds.map { TimeInterval($0) },
        cancellation: cancellation)
      return WireMapping.outcome(result == .mail ? "mail" : "timeout")
    default:
      throw RequestError.badRequest("not an agent operation")
    }
  }

  /// A page of events, or a follow when the request waits. The arguments are `after` (a position,
  /// 0 by default), `wait` (seconds), `run` and `end`.
  func performEvents(
    token: CredentialToken, arguments: Arguments, cancellation: WaitCancellation
  ) throws -> FollowOutcome {
    let after = try arguments.optionalInteger("after") ?? 0
    if after < 0 { throw RequestError.badRequest("after must not be negative") }
    let seconds = try arguments.optionalInteger("wait") ?? 0
    if seconds < 0 { throw RequestError.badRequest("wait must not be negative") }
    return try follow.events(
      token: token, run: try arguments.optionalString("run"), after: after,
      wait: TimeInterval(seconds), end: try arguments.optionalBool("end") ?? false,
      cancellation: cancellation, fit: fitted)
  }

  /// The page cut so that its answer, as it is encoded, fits one frame. The service cut already
  /// keeps a safe distance; this is the check on the real bytes, whatever the names and the text.
  /// One event that does not fit alone cannot be shown at any cut: that is an error that names it.
  func fitted(_ page: EventPage) throws -> EventPage {
    func encodedSize(_ candidate: EventPage) throws -> Int {
      try WireCoding.encode(WireResponse.success(WireMapping.eventPage(candidate))).count
    }
    if try encodedSize(page) <= frameMaximum { return page }
    guard let first = page.events.first else { return page }
    guard page.events.count > 1, try encodedSize(page.prefix(1)) <= frameMaximum else {
      throw EventsError.frameTooLarge(position: first.position, limit: frameMaximum)
    }
    var fits = 1
    var tooMany = page.events.count
    while tooMany - fits > 1 {
      let middle = (fits + tooMany) / 2
      if try encodedSize(page.prefix(middle)) <= frameMaximum {
        fits = middle
      } else {
        tooMany = middle
      }
    }
    return page.prefix(fits)
  }

  /// The starter's page, cut to the frame. The smallest frame holds more than one entry.
  func performWaiting(token: CredentialToken, arguments: Arguments) throws -> WireValue {
    let cursor = try arguments.optionalString("after").map { text in
      let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
      guard parts.count == 2, let oldest = Int64(parts[0]), !parts[1].isEmpty else {
        throw RequestError.badRequest("argument after is not a next of this list")
      }
      return StartCursor(oldestAtMilliseconds: oldest, agent: PrincipalID(String(parts[1])))
    }
    var page = try startRules.waiting(
      starterToken: token, after: cursor,
      limit: try arguments.optionalInteger("limit").map { Int(clamping: $0) })
    while page.agents.count > 1,
      try WireCoding.encode(WireResponse.success(WireMapping.waitingPage(page))).count
        > frameMaximum
    {
      page = page.prefix(page.agents.count - 1)
    }
    return WireMapping.waitingPage(page)
  }

  func performReserve(token: CredentialToken, arguments: Arguments) throws -> WireValue {
    let answer = try starts.reserve(
      agent: PrincipalID(try arguments.string("agent")), kind: try arguments.string("kind"),
      sessionID: try arguments.string("session_id"), starterToken: token)
    return WireMapping.startAnswer(answer)
  }

  func performStartList(token: CredentialToken, arguments: Arguments) throws -> WireValue {
    let open = try arguments.optionalBool("open") ?? false
    let latest = try arguments.optionalBool("latest") ?? false
    guard !(open && latest) else {
      throw RequestError.badRequest("open and latest cannot be asked together")
    }
    let query = StartQuery(
      agent: try arguments.optionalString("agent").map { PrincipalID($0) },
      selection: latest ? .latest : open ? .open : .all,
      before: try arguments.optionalInteger("after"))
    var page = try startList.list(
      query, limit: try arguments.optionalInteger("limit").map { Int(clamping: $0) }, token: token)
    while page.starts.count > 1,
      try WireCoding.encode(WireResponse.success(WireMapping.startPage(page))).count > frameMaximum
    {
      page = page.prefix(page.starts.count - 1)
    }
    return WireMapping.startPage(page)
  }

  func performReport(token: CredentialToken, arguments: Arguments) throws -> WireValue {
    let result: StartResult = try arguments.oneOf("result")
    let start = try arguments.integer("start")
    try endings.report(start: start, result: result, starterToken: token)
    return .object(["start": .integer(start), "result": .string(result.rawValue)])
  }

  /// The report as the request words it. It names no principal: the token does.
  private static func sessionReport(_ arguments: Arguments) throws -> SessionReport {
    guard arguments.values["principal"] == nil else {
      throw RequestError.badRequest("presence.report takes no principal: the token names it")
    }
    return SessionReport(
      client: try arguments.string("client"), coverage: try arguments.oneOf("coverage"),
      sessionID: try arguments.string("session_id"), state: try arguments.oneOf("state"),
      turn: try arguments.oneOf("turn"), processID: try arguments.optionalInteger("client_pid"))
  }
}
