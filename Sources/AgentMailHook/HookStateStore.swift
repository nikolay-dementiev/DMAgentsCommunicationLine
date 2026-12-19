import AgentMailAdapters
import CryptoKit
import Foundation

/// What the hook remembers between turns: which items a session was already told about, and when
/// it forced turns of the agent. Read, decide and write happen under one lock, and the record is
/// written before the caller forces the turn: any doubt ends in an error, never in a block.
public struct HookStateStore: Sendable {
  public enum Claim: Sendable, Equatable {
    /// Recorded: the caller forces one turn.
    case block
    case nothingNew
    case ceiling
  }

  public struct Fault: Error, CustomStringConvertible {
    public let description: String
  }

  private protocol Versioned: Codable {
    var version: Int { get }
  }

  private struct Session: Versioned {
    var version = 1
    var announced: [String] = []
  }

  private struct Agent: Versioned {
    var version = 1
    var blocks: [Double] = []
  }

  private static let announcedLimit = 4000

  private let folder: String
  private let client: ClientKind
  private let now: @Sendable () -> Date
  private let callerID: UInt32
  private let complain: @Sendable (String) -> Void

  public init(
    stateDir: String, client: ClientKind, now: @escaping @Sendable () -> Date = { Date() },
    callerID: UInt32 = getuid(), complain: @escaping @Sendable (String) -> Void
  ) {
    self.folder = "\(stateDir)/hook"
    self.client = client
    self.now = now
    self.callerID = callerID
    self.complain = complain
  }

  /// `keys` are the items waiting now; `binding` names the entry of `wake.json` they were counted
  /// for. Only digests are stored.
  public func claim(session: String, binding: String, keys: [String]) throws -> Claim {
    try decide(session: session, binding: binding, keys: keys, write: true)
  }

  /// What `claim` would answer now, under the same lock and by the same rules, writing nothing.
  public func preview(session: String, binding: String, keys: [String]) throws -> Claim {
    try decide(session: session, binding: binding, keys: keys, write: false)
  }

  private func decide(session: String, binding: String, keys: [String], write: Bool) throws
    -> Claim
  {
    guard !keys.isEmpty else { return .nothingNew }
    try prepare()
    return try FlockLock.withLock(at: "\(folder)/lock", timeout: 0.5) {
      let sessionPath = "\(folder)/\(client.rawValue)-\(Self.digest(session)).json"
      var told = try load(sessionPath, or: Session())
      let current = keys.map { Self.digest("\(binding)\n\($0)") }
      let known = Set(told.announced)
      guard current.contains(where: { !known.contains($0) }) else { return .nothingNew }

      let agentPath = "\(folder)/agent.json"
      var agent = try load(agentPath, or: Agent())
      let time = now().timeIntervalSince1970
      agent.blocks = agent.blocks.filter { time - $0 < 86_400 }
      guard agent.blocks.filter({ time - $0 < 3600 }).count < HookLimits.blocksPerHour,
        agent.blocks.count < HookLimits.blocksPerDay
      else { return .ceiling }

      guard write else { return .block }
      agent.blocks.append(time)
      try save(agent, to: agentPath)
      let kept = told.announced.filter { !current.contains($0) }
      told.announced = Array((kept + current).suffix(max(Self.announcedLimit, current.count)))
      try save(told, to: sessionPath)
      removeOld(except: sessionPath)
      return .block
    }
  }

  private func prepare() throws {
    try FileManager.default.createDirectory(
      atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try FileTrust.check(path: folder, kind: .directory, label: "hook state", callerID: callerID)
    var info = stat()
    guard lstat(folder, &info) == 0, info.st_mode & 0o200 != 0 else {
      throw Fault(description: "hook state \(folder) cannot be written")
    }
  }

  /// A document that does not parse is set aside, so that the next turn starts afresh.
  private func load<Document: Versioned>(_ path: String, or empty: Document) throws -> Document {
    guard try NoFollow.exists(path) else { return empty }
    try FileTrust.check(path: path, kind: .regularFile, label: "hook state", callerID: callerID)
    var info = stat()
    guard lstat(path, &info) == 0, info.st_size <= HookLimits.stateBytes else {
      throw Fault(description: "hook state \(path) is over \(HookLimits.stateBytes) bytes")
    }
    let data = try NoFollow.readData(path)
    let document: Document
    do {
      document = try JSONDecoder().decode(Document.self, from: data)
    } catch {
      guard rename(path, "\(path).broken") == 0 else {
        throw Fault(description: "hook state \(path) is broken and cannot be set aside")
      }
      throw Fault(description: "hook state \(path) was broken and is set aside: \(error)")
    }
    // Left in place: a later release may have written it.
    guard document.version == 1 else {
      throw Fault(description: "hook state \(path) has version \(document.version)")
    }
    return document
  }

  private func save(_ document: some Encodable, to path: String) throws {
    try AtomicFile.replace(path: path, with: JSONEncoder().encode(document))
  }

  private func removeOld(except current: String) {
    let limit = now() - HookLimits.stateRetention
    do {
      for name in try FileManager.default.contentsOfDirectory(atPath: folder)
      where name.hasPrefix("\(client.rawValue)-") {
        let path = "\(folder)/\(name)"
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        if path != current, let modified = attributes[.modificationDate] as? Date, modified < limit
        {
          try FileManager.default.removeItem(atPath: path)
        }
      }
    } catch {
      complain("old hook state not removed: \(error)")
    }
  }

  private static func digest(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }
}
