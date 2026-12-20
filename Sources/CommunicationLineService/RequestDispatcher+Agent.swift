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
      cancellation: cancellation)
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
