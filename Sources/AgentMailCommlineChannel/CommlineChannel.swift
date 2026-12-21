import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import Foundation

/// commline, reached only through its `commline` program with `--json`. The token file is passed
/// as a path and is never opened, copied, printed or logged here.
public struct CommlineChannel: Channel {
  public let id: ChannelID = .commline

  let config: AgentSettings.CommlineChannel
  private let peers: [Peer]
  let runner: any ProcessRunner
  let timeout: Duration
  /// How many inbox pages are enough; nil reads them all.
  let pageLimit: Int?

  public init(
    config: AgentSettings.CommlineChannel, peers: [Peer], runner: any ProcessRunner,
    timeout: Duration = .seconds(5), pageLimit: Int? = nil
  ) {
    self.pageLimit = pageLimit
    self.config = config
    self.peers = peers
    self.runner = runner
    self.timeout = timeout
  }

  /// The largest frame the service may be set to send, so that no answer of its own is cut.
  public static let outputLimit = 16_777_216

  public func deliver(_ mail: OutgoingMail, to peer: Peer) async throws -> DeliveryResult {
    guard let principal = peer.principalID else {
      throw ChannelError.refused("peer \(peer.name) has no principal id, so no commline identity")
    }
    let bodyFile = FileManager.default.temporaryDirectory
      .appendingPathComponent("agent-mail-\(UUID().uuidString)").path
    do {
      try AtomicFile.replace(path: bodyFile, with: Data(mail.body.utf8))
    } catch {
      throw ChannelError.unavailable("cannot write a temporary body file: \(error)")
    }
    defer { try? FileManager.default.removeItem(atPath: bodyFile) }
    let result = try await execute([
      "send", "--to", principal, "--subject", "[\(mail.tag)] \(mail.subject)",
      "--body-file", bodyFile, "--mail-id", mail.mailID,
    ])
    if result.status == 0 { return .delivered }
    if CommlineFault.code(of: result) == "duplicate_mail_id" { return .alreadyThere }
    throw CommlineFault.error(for: result, timeout: timeout)
  }

  public func pending() async throws -> [ChannelCopy] {
    var copies: [ChannelCopy] = []
    var cursor: Int?
    for _ in 0..<(pageLimit ?? 1000) {
      let document = try await json(["inbox"] + (cursor.map { ["--after", String($0)] } ?? []))
      guard let entries = document["entries"] as? [[String: Any]] else {
        throw ChannelError.unavailable("commline inbox answered without an entries list")
      }
      for entry in entries {
        guard let copy = copy(from: entry) else {
          let id = entry["id"] as? String ?? "?"
          throw ChannelError.unavailable("commline inbox entry \(id) is missing a field")
        }
        copies.append(copy)
      }
      if let raw = document["next"], !(raw is NSNull), !(raw is Int) {
        throw ChannelError.unavailable("commline inbox next cursor is not an integer")
      }
      guard let next = document["next"] as? Int else { return copies }
      if let cursor, next <= cursor {
        throw ChannelError.unavailable("commline inbox cursor does not advance (\(next))")
      }
      cursor = next
    }
    // A caller that asked for a few pages has what it asked for.
    if pageLimit != nil { return copies }
    throw ChannelError.unavailable("commline inbox has too many pages")
  }

  public func readCopy(_ copy: ChannelCopy) async throws -> ChannelCopy {
    let document = try await json(["read", copy.reference])
    guard let body = document["body"] as? String else {
      throw ChannelError.unavailable("commline read answered without a body")
    }
    return ChannelCopy(
      channel: copy.channel, key: copy.key, reference: copy.reference, from: copy.from,
      fromResolved: copy.fromResolved, tag: copy.tag, subject: copy.subject,
      receivedMs: copy.receivedMs, body: body, parsed: copy.parsed)
  }

  public func acknowledge(handled: LedgerSnapshot) async throws -> [ItemKey] {
    var acknowledged: [ItemKey] = []
    var failure: ChannelError?
    for copy in try await pending() where handled.contains(copy.key) {
      do {
        let result = try await execute(["acknowledge", copy.reference])
        if result.status == 0 {
          acknowledged.append(copy.key)
        } else {
          failure = CommlineFault.error(for: result, timeout: timeout)
        }
      } catch let error as ChannelError {
        failure = error
      }
    }
    if let failure { throw failure }
    return acknowledged
  }

  public func probe() async throws {
    _ = try await json(["inbox"])
  }

  // MARK: - Running commline

  func execute(_ command: [String], limit: Duration? = nil) async throws -> ProcessResult {
    let arguments =
      ["--store", config.store, "--token-file", config.tokenFile, "--json"] + command
    let spec = ProcessSpec(
      executable: config.binary, arguments: arguments,
      environment: ["PATH": "/usr/bin:/bin", "LC_ALL": "C"], outputLimit: Self.outputLimit)
    do {
      return try await runner.run(spec, timeout: limit ?? timeout)
    } catch {
      throw ChannelError.unavailable("cannot run commline: \(error)")
    }
  }

  func json(_ command: [String]) async throws -> [String: Any] {
    let result = try await execute(command)
    guard result.status == 0 else { throw CommlineFault.error(for: result, timeout: timeout) }
    // Only an answer that is read is spoiled by a cut; elsewhere the exit status says enough.
    if result.truncated {
      throw ChannelError.unavailable(
        "the commline answer is cut: longer than \(Self.outputLimit) bytes, or left open")
    }
    guard let object = try? JSONSerialization.jsonObject(with: result.stdout),
      let document = object as? [String: Any]
    else { throw ChannelError.unavailable("commline answered with something that is not JSON") }
    return document
  }

  private func copy(from entry: [String: Any]) -> ChannelCopy? {
    guard let id = entry["id"] as? String, let mailID = entry["mail_id"] as? String,
      let sender = entry["sender"] as? String, let subject = entry["subject"] as? String
    else { return nil }
    let peer = peers.first { $0.principalID == sender }
    let (tag, text) = Self.splitTag(subject)
    return ChannelCopy(
      channel: .commline, key: ItemKey(mailID: mailID), reference: id,
      from: peer?.name ?? sender, fromResolved: peer != nil, tag: tag, subject: text,
      receivedMs: entry["created_at_ms"] as? Int ?? 0, body: nil, parsed: true)
  }

  /// The facade writes the commline subject as `[TAG] subject`.
  static func splitTag(_ subject: String) -> (String, String) {
    guard subject.hasPrefix("["), let close = subject.firstIndex(of: "]") else {
      return ("", subject)
    }
    let tag = String(subject[subject.index(after: subject.startIndex)..<close])
    var rest = subject[subject.index(after: close)...]
    if rest.hasPrefix(" ") { rest = rest.dropFirst() }
    return (tag, String(rest))
  }
}

enum CommlineFault {
  /// The error code, from the JSON error document or the plain `commline: <code>: ...` line.
  static func code(of result: ProcessResult) -> String? {
    let text = String(decoding: result.stderr, as: UTF8.self)
    for line in text.split(separator: "\n").reversed() {
      if let data = line.data(using: .utf8),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let error = object["error"] as? [String: Any], let code = error["code"] as? String
      {
        return code
      }
      if line.hasPrefix("commline: ") {
        let parts = line.dropFirst("commline: ".count).split(separator: ":", maxSplits: 1)
        if let first = parts.first, first.allSatisfy({ $0.isLowercase || $0 == "_" }) {
          return String(first)
        }
      }
    }
    return nil
  }

  static func error(for result: ProcessResult, timeout: Duration) -> ChannelError {
    if result.timedOut { return .unavailable("commline timed out after \(timeout)") }
    let label: String
    switch result.status {
    case 3: label = "service unreachable"
    case 4: label = "authentication refused"
    case 5: label = "permission refused"
    case 6: label = "not found"
    case 7: label = "input refused"
    case 8: label = "protocol error"
    case 10: label = "token file unusable"
    case 11: label = "commline not installed"
    default: label = "failed"
    }
    let code = code(of: result).map { ", \($0)" } ?? ""
    return .unavailable("commline \(label) (exit \(result.status)\(code))")
  }
}
