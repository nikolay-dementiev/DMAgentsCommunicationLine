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
  func staleSettings(_ reason: String, json: Bool) -> RunResult {
    fail(
      "stale_settings",
      "the settings script failed and \(reason); nothing was sent", status: .failed, json: json)
  }

  func sendFailure(_ error: SendError, json: Bool) -> RunResult {
    switch error {
    case .unknownPeer: return fail("usage", "\(error)", status: .usage, json: json)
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

  /// Why the state folder cannot hold this agent's ledger, outbox and locks: it must be a real
  /// folder of the caller that nobody else can write. A missing one is made later, private.
  static func refusal(ofStateFolder path: String) -> String? {
    var info = stat()
    if lstat(path, &info) != 0, errno == ENOENT { return nil }
    do {
      try FileTrust.check(path: path, kind: .directory, label: "state folder", callerID: getuid())
      return nil
    } catch {
      return "\(error); nothing was read or written there"
    }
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
