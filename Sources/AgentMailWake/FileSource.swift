import AgentMailAdapters
import AgentMailDomain
import AgentMailHook
import AgentMailKit
import AgentMailWakeState
import Foundation

/// The mail of file mailboxes. A mailbox is looked at with `lstat` only until its signature, and
/// the signature of its ledger, changes; then the file channel counts the unhandled items.
public final class FileSource: RowSource, @unchecked Sendable {
  private struct Cached {
    var signature: String
    var count: Int
  }

  private let master: MasterFile
  private let peeker: any FilePeeker
  private let lock = NSLock()
  private var cache: [String: Cached] = [:]
  /// Where the next tick starts looking. A mailbox that fails still spends the budget of its tick, so
  /// the next tick starts after the last one looked at, and none stays behind failing ones for good.
  private var start = 0

  public init(master: MasterFile, peeker: any FilePeeker = ChannelFilePeeker()) {
    self.master = master
    self.peeker = peeker
  }

  public func read() async -> SourceReading {
    var reading = SourceReading()
    var peeks = 0
    let agents = master.agents.values.filter {
      $0.file != nil && $0.mode != .commline && master.families[$0.family] != nil
    }.sorted { $0.name < $1.name }
    let bounded = Array(agents.prefix(WakeLimits.rows))
    let first = lock.withLock { bounded.isEmpty ? 0 : start % bounded.count }
    var lastPeeked: Int?
    defer {
      if let lastPeeked, !bounded.isEmpty {
        lock.withLock { start = (first + lastPeeked + 1) % bounded.count }
      }
    }
    for offset in bounded.indices {
      let agent = bounded[(first + offset) % bounded.count]
      guard let file = agent.file else { continue }
      let source = "file:\(agent.family)/\(agent.name)"
      let key = agent.commline?.principalID ?? "\(agent.family)/\(agent.name)"
      let signature: String
      do {
        signature = try Self.signature(
          mailbox: file.mailbox, ledger: "\(agent.stateDir)/ledger.jsonl", seen: file.seen)
      } catch {
        reading.problems.append(
          SourceProblem(source: source, category: "mailbox_unfit", detail: agent.name))
        continue
      }
      let cached = lock.withLock { cache[agent.name] }
      var count = cached?.count ?? 0
      if cached?.signature != signature, peeks < WakeLimits.peeksPerTick,
        !signature.hasPrefix("absent")
      {
        peeks += 1
        lastPeeked = offset
        switch await peeker.unhandled(settings(agent, file)) {
        case .count(let found):
          count = found
          lock.withLock { cache[agent.name] = Cached(signature: signature, count: found) }
        case .fault:
          reading.problems.append(
            SourceProblem(source: source, category: "mailbox_unreadable", detail: agent.name))
          continue
        }
      } else if signature.hasPrefix("absent") {
        count = 0
      } else if cached == nil {
        // Not counted yet and the budget of this tick is spent: no count is not "no mail".
        reading.problems.append(
          SourceProblem(source: source, category: "mailbox_deferred", detail: agent.name))
        continue
      }
      let listening: Bool
      do {
        listening = try FlockWaiterLock(path: "\(agent.stateDir)/waiter.lock").isHeld()
      } catch {
        // Nobody-listens is a claim; an unreadable lock proves nothing, so the agent is left out
        // of this tick and keeps its state.
        reading.problems.append(
          SourceProblem(source: source, category: "waiter_lock_unreadable", detail: agent.name))
        continue
      }
      reading.rows.append(
        SourceRow(
          key: key, name: agent.name, family: agent.family, source: "file", pending: count,
          delivery: listening ? .wakes : .nothing, client: nil, sessionOpen: false,
          busySince: nil))
    }
    return reading
  }

  private func settings(_ agent: MasterFile.Agent, _ file: AgentSettings.FileChannel)
    -> AgentSettings
  {
    AgentSettings(
      agent: agent.name, family: agent.family, mode: .file, stateDir: agent.stateDir, file: file,
      commline: nil, peers: master.peers(of: agent.name))
  }

  private struct Unfit: Error {}

  /// The identity of what the count depends on: the mailbox, the ledger of handled mail and the
  /// cursor. A file that is not a regular file of the caller, or is over its limit, is refused
  /// before anything opens it: a pipe would be waited for.
  private static func signature(mailbox: String, ledger: String, seen: String) throws -> String {
    let parts = [
      try identity(mailbox, limit: HookLimits.mailboxBytes),
      try identity(ledger, limit: HookLimits.ledgerBytes),
      try identity(seen, limit: HookLimits.stateBytes),
    ]
    return parts.joined(separator: "|")
  }

  private static func identity(_ path: String, limit: Int) throws -> String {
    var info = stat()
    guard lstat(path, &info) == 0 else {
      if errno == ENOENT { return "absent" }
      throw Unfit()
    }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_size <= limit else {
      throw Unfit()
    }
    let time = info.st_mtimespec
    return "\(info.st_ino):\(info.st_size):\(time.tv_sec).\(time.tv_nsec)"
  }
}
