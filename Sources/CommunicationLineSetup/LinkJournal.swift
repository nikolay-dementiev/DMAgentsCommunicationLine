import CommunicationLineInstall
import Foundation

/// What `setup link` wrote of one plan. The line that says a file is about to be written holds
/// everything that taking it back needs, and is on disk before the write.
public final class LinkJournal {
  public struct Intent: Equatable, Sendable {
    public let path: String
    public let agent: String
    /// The bytes added at the end of the file.
    public let added: Data
    /// The hash of the file as it was read, or `absent`.
    public let before: String
    /// The hash of the file with the bytes added.
    public let after: String
    /// The name beside the file that the write used.
    public let temporary: String

    public init(
      path: String, agent: String, added: Data, before: String, after: String, temporary: String
    ) {
      self.path = path
      self.agent = agent
      self.added = added
      self.before = before
      self.after = after
      self.temporary = temporary
    }
  }

  /// A file beside a file of the person, named by an intent, and what it may hold that is ours.
  public struct Left: Equatable, Sendable {
    public let name: String
    public let before: String
    public let after: String
  }

  public struct State: Equatable, Sendable {
    /// The last intent of each file.
    public var intents: [String: Intent] = [:]
    /// Every temporary name an intent used, in order, for the files that have no `done` line.
    public var temporaries: [String: [Left]] = [:]
    public var done: Set<String> = []

    public init() {}
  }

  private static let limit = 4 << 20

  public private(set) var state = State()
  public let url: URL
  private let descriptor: Int32
  /// Set for a reader that must leave the file as it is.
  private var readOnly = false

  private init(url: URL, descriptor: Int32) {
    self.url = url
    self.descriptor = descriptor
  }

  deinit {
    // A program started meanwhile can hold a copy of the descriptor for a moment; closing alone
    // would leave the lock with it.
    flock(descriptor, LOCK_UN)
    close(descriptor)
  }

  /// `kind` is `link`, or `undo` for the record of what `setup undo` wrote.
  public static func url(_ planSHA256: String, home: URL, kind: String = "link") -> URL {
    HostLayout(home: home).supportFolder.appendingPathComponent(
      "setup/\(planSHA256).\(kind).jsonl")
  }

  /// Opens the record of the plan and holds it until the object goes: one run at a time links a plan.
  public static func open(planSHA256: String, home: URL, kind: String = "link") throws
    -> LinkJournal
  {
    let url = url(planSHA256, home: home, kind: kind)
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    } catch {
      throw ApplyJournal.Failure.unwritable(error.localizedDescription)
    }
    let descriptor = Darwin.open(
      url.path, O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw ApplyJournal.Failure.unwritable(Self.reason()) }
    let journal = LinkJournal(url: url, descriptor: descriptor)
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw ApplyJournal.Failure.busy }
    guard fchmod(descriptor, 0o600) == 0 else {
      throw ApplyJournal.Failure.unwritable(Self.reason())
    }
    try journal.load(planSHA256: planSHA256)
    return journal
  }

  /// What was written of the plan, without writing a byte or making a record for a plan that has
  /// none. Refused while a run holds it.
  public static func read(planSHA256: String, home: URL, kind: String = "link") throws -> State {
    guard FileManager.default.fileExists(atPath: url(planSHA256, home: home, kind: kind).path)
    else { return State() }
    return try reader(planSHA256: planSHA256, home: home, kind: kind, lock: true).state
  }

  /// What the record says, without a lock and without writing a byte: for `setup doctor`.
  static func snapshot(planSHA256: String, home: URL, kind: String = "link") throws -> State {
    guard FileManager.default.fileExists(atPath: url(planSHA256, home: home, kind: kind).path)
    else { return State() }
    return try reader(planSHA256: planSHA256, home: home, kind: kind, lock: false).state
  }

  private static func reader(planSHA256: String, home: URL, kind: String, lock: Bool) throws
    -> LinkJournal
  {
    let url = url(planSHA256, home: home, kind: kind)
    let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { throw ApplyJournal.Failure.unwritable(Self.reason()) }
    let journal = LinkJournal(url: url, descriptor: descriptor)
    journal.readOnly = true
    if lock, flock(descriptor, LOCK_EX | LOCK_NB) != 0 { throw ApplyJournal.Failure.busy }
    try journal.load(planSHA256: planSHA256)
    return journal
  }

  /// Written down, and on disk, before the file is touched.
  public func intend(_ intent: Intent) throws {
    try append([
      "event": "intent", "path": intent.path, "agent": intent.agent,
      "added": intent.added.base64EncodedString(), "before": intent.before,
      "after": intent.after, "temporary": intent.temporary,
    ])
  }

  public func done(_ path: String) throws {
    try append(["event": "done", "path": path])
  }

  // MARK: - File

  private static func reason() -> String { String(cString: strerror(errno)) }

  private func load(planSHA256: String) throws {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
      let count = pread(descriptor, &buffer, buffer.count, off_t(data.count))
      guard count >= 0 else { throw ApplyJournal.Failure.unwritable(Self.reason()) }
      if count == 0 { break }
      data.append(contentsOf: buffer[0..<count])
      guard data.count <= Self.limit else { throw ApplyJournal.Failure.damaged }
    }
    // A line without its end was cut by a crash: the write it spoke of did not begin.
    let whole = data.lastIndex(of: UInt8(ascii: "\n")).map { data[...$0] } ?? Data()
    if whole.count < data.count, !readOnly {
      guard ftruncate(descriptor, off_t(whole.count)) == 0 else {
        throw ApplyJournal.Failure.unwritable(Self.reason())
      }
    }
    let lines = whole.split(separator: UInt8(ascii: "\n"))
    guard !lines.isEmpty else {
      guard !readOnly else { return }
      try append(["event": "begin", "plan_sha256": planSHA256])
      return
    }
    for (index, line) in lines.enumerated() {
      guard let entry = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
        entry["v"] as? Int == 1, (index == 0) == (entry["event"] as? String == "begin"),
        index > 0 || entry["plan_sha256"] as? String == planSHA256
      else { throw ApplyJournal.Failure.damaged }
      try apply(entry)
    }
  }

  private func apply(_ entry: [String: Any]) throws {
    let damaged = ApplyJournal.Failure.damaged
    switch entry["event"] as? String {
    case "begin": return
    case "intent":
      guard let path = entry["path"] as? String, let agent = entry["agent"] as? String,
        let added = (entry["added"] as? String).flatMap({ Data(base64Encoded: $0) }),
        let before = entry["before"] as? String, let after = entry["after"] as? String,
        let temporary = entry["temporary"] as? String
      else { throw damaged }
      state.intents[path] = Intent(
        path: path, agent: agent, added: added, before: before, after: after,
        temporary: temporary)
      state.temporaries[path, default: []].append(
        .init(name: temporary, before: before, after: after))
      state.done.remove(path)
    case "done":
      guard let path = entry["path"] as? String, state.intents[path] != nil else { throw damaged }
      state.done.insert(path)
    default: throw damaged
    }
  }

  private func append(_ fields: [String: Any]) throws {
    var entry = fields
    entry["v"] = 1
    var line: Data
    do {
      line = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])
    } catch {
      throw ApplyJournal.Failure.unwritable(error.localizedDescription)
    }
    line.append(UInt8(ascii: "\n"))
    let written = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    guard written == line.count, fsync(descriptor) == 0 else {
      throw ApplyJournal.Failure.unwritable(Self.reason())
    }
    try apply(entry)
  }
}
