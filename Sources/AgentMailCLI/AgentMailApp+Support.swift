import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import Foundation

/// What a run produced: the text for both streams and the exit status.
public struct RunResult: Equatable, Sendable {
  public let rendered: Rendered
  public let status: Int32
}

final class Complaints: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []
  func add(_ line: String) { lock.withLock { lines.append(line) } }
  var text: String { lock.withLock { lines.map { "agent-mail: \($0)\n" }.joined() } }
}

extension AgentMailApp {
  /// The cached settings can still list a contact the owner has since removed, so a mail to a
  /// contact goes out only on settings the script has just printed.
  func isForeignRecipient(_ to: String, _ context: Context) -> Bool {
    guard case .found(let peer) = Peer.resolve(to, among: context.settings.peers) else {
      return false
    }
    return context.settings.isForeign(peer)
  }

  func staleSettings(_ reason: String, json: Bool) -> RunResult {
    fail(
      "stale_settings",
      "the settings script failed and \(reason); nothing was sent", status: .failed, json: json)
  }

  func sendFailure(_ error: SendError, json: Bool) -> RunResult {
    switch error {
    case .unknownPeer, .ambiguousPeer:
      return fail("usage", "\(error)", status: .usage, json: json)
    case .unknownMailID: return fail("unknown_mail_id", "\(error)", status: .failed, json: json)
    case .outboxUnavailable:
      return fail("outbox_unavailable", "\(error)", status: .failed, json: json)
    }
  }

  func itemFailure(_ error: ItemError, json: Bool) -> RunResult {
    switch error {
    case .invalidKey: return fail("usage", "\(error)", status: .usage, json: json)
    case .unknownKey: return fail("unknown_key", "\(error)", status: .failed, json: json)
    case .ambiguousKey: return fail("ambiguous_key", "\(error)", status: .usage, json: json)
    case .ledgerUnavailable:
      return fail("ledger_unavailable", "\(error)", status: .failed, json: json)
    case .unavailable: return fail("unavailable", "\(error)", status: .failed, json: json)
    }
  }

  func fail(_ code: String, _ message: String, status: ExitStatus, json: Bool) -> RunResult {
    RunResult(
      rendered: Renderers.failure(code: code, message: message, json: json), status: status.rawValue
    )
  }

  static func name(of command: Command) -> String {
    switch command {
    case .status: return "status"
    case .send: return "send"
    case .resend: return "resend"
    case .inbox: return "inbox"
    case .read: return "read"
    case .ack: return "ack"
    case .wait: return "wait"
    }
  }
}
