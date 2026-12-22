import CommunicationLineInstall
import Foundation

/// What `setup apply` has run of one plan. Every step is written down before it runs, so that a
/// run that was cut off can be continued. It holds paths and hashes, never a token.
public final class ApplyJournal {
  public enum Failure: Error, Equatable {
    case busy
    case damaged
    case unwritable(String)
  }

  public struct State: Equatable, Sendable {
    public var started: Set<String> = []
    public var done: Set<String> = []
    /// The hash of each file as the last done step that lists it left it.
    public var after: [String: String] = [:]
    public var finished = false
    /// The principal each done `agent add` step made.
    public var made: [String: String] = [:]
    /// For a done `grant add` or `rule add`: whether the run added it or found it there. A step
    /// without an entry cannot be told.
    public var added: [String: Bool] = [:]
    /// What `setup undo` has taken back; a later undo leaves it, whoever has made it again.
    public var undone: Set<String> = []
    /// Steps begun and not yet ended, and steps that a run of them may have changed something.
    var unfinished: Set<String> = []
    var changed: Set<String> = []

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

  /// Opens the journal of the plan and holds it until the object goes, so that one run at a time
  /// applies a plan.
  public static func open(planSHA256: String, home: URL) throws -> ApplyJournal {
    let url = url(planSHA256, home: home)
    let folder = url.deletingLastPathComponent()
    do {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    } catch {
      throw Failure.unwritable(error.localizedDescription)
    }
    let descriptor = Darwin.open(
      url.path, O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw Failure.unwritable(Self.reason()) }
    let journal = ApplyJournal(url: url, descriptor: descriptor)
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
    guard fchmod(descriptor, 0o600) == 0 else { throw Failure.unwritable(Self.reason()) }
    try journal.load(planSHA256: planSHA256)
    return journal
  }

  /// What was run of the plan, without writing a byte or making a journal for a plan that has
  /// none. Refused while a run holds it.
  public static func read(planSHA256: String, home: URL) throws -> State {
    guard FileManager.default.fileExists(atPath: url(planSHA256, home: home).path) else {
      return State()
    }
    return try reader(planSHA256: planSHA256, home: home, lock: true).state
  }

  /// What the record says, without a lock and without writing a byte: for `setup doctor`.
  static func snapshot(planSHA256: String, home: URL) throws -> State {
    try reader(planSHA256: planSHA256, home: home, lock: false).state
  }

  private static func reader(planSHA256: String, home: URL, lock: Bool) throws -> ApplyJournal {
    let url = url(planSHA256, home: home)
    let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { throw Failure.unwritable(Self.reason()) }
    let journal = ApplyJournal(url: url, descriptor: descriptor)
    journal.readOnly = true
    // A run that writes holds the record; what it has written so far is not the whole of it.
    if lock, flock(descriptor, LOCK_EX | LOCK_NB) != 0 { throw Failure.busy }
    try journal.load(planSHA256: planSHA256)
    return journal
  }

  static func url(_ planSHA256: String, home: URL) -> URL {
    HostLayout(home: home).supportFolder.appendingPathComponent("setup/\(planSHA256).jsonl")
  }

  public func start(_ step: String, writes: [SetupPlan.Write]) throws {
    try append(["event": "start", "step": step, "writes": Self.list(writes)])
  }

  public func done(
    _ step: String, writes: [SetupPlan.Write], made: String? = nil, added: Bool? = nil
  ) throws {
    var fields: [String: Any] = ["event": "done", "step": step, "writes": Self.list(writes)]
    fields["made"] = made
    fields["added"] = added
    try append(fields)
  }

  public func failed(_ step: String, code: String) throws {
    try append(["event": "failed", "step": step, "code": code])
  }

  public func undone(_ key: String) throws {
    try append(["event": "undone", "key": key])
  }

  public func finish() throws {
    try append(["event": "end"])
  }

  /// Begins a plan that was finished before and whose files are gone.
  public func restart() throws {
    try append(["event": "again"])
  }

  // MARK: - File

  private static func reason() -> String { String(cString: strerror(errno)) }

  private static func list(_ writes: [SetupPlan.Write]) -> [[String: String]] {
    writes.map { ["path": $0.path, "hash": $0.before ?? "absent"] }
  }

  private func load(planSHA256: String) throws {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
      let count = pread(descriptor, &buffer, buffer.count, off_t(data.count))
      guard count >= 0 else { throw Failure.unwritable(Self.reason()) }
      if count == 0 { break }
      data.append(contentsOf: buffer[0..<count])
      guard data.count <= Self.limit else { throw Failure.damaged }
    }
    // A line without its end was cut by a crash: the step it spoke of has not run.
    let whole = data.lastIndex(of: UInt8(ascii: "\n")).map { data[...$0] } ?? Data()
    if whole.count < data.count, !readOnly {
      guard ftruncate(descriptor, off_t(whole.count)) == 0 else {
        throw Failure.unwritable(Self.reason())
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
      else { throw Failure.damaged }
      try apply(entry)
    }
  }

  private func apply(_ entry: [String: Any]) throws {
    let step = entry["step"] as? String
    switch (entry["event"] as? String, step) {
    case ("begin", _): return
    case ("failed", .some(let step)):
      state.unfinished.remove(step)
      // A program that refused changed nothing now. What an earlier run of the step did stays.
      if entry["code"] as? String != "refused" {
        state.changed.insert(step)
      } else if !state.changed.contains(step) {
        state.started.remove(step)
      }
    case ("start", .some(let step)):
      if state.unfinished.contains(step) { state.changed.insert(step) }
      state.unfinished.insert(step)
      state.started.insert(step)
    case ("again", _):
      // What an earlier run of this plan added stays the plan's own.
      // Unless it was taken back since: what is found there again is then someone else's.
      let added = state.added.filter {
        $0.value && !state.undone.contains("grant:" + $0.key)
          && !state.undone.contains("rule:" + $0.key)
      }
      state = State()
      state.added = added
    case ("end", _): state.finished = true
    case ("undone", _):
      guard let key = entry["key"] as? String else { throw Failure.damaged }
      state.undone.insert(key)
    case ("done", .some(let step)):
      guard let writes = entry["writes"] as? [[String: String]] else { throw Failure.damaged }
      state.done.insert(step)
      if let made = entry["made"] as? String { state.made[step] = made }
      if let added = entry["added"] as? Bool, state.added[step] != true {
        state.added[step] = added
      }
      state.unfinished.remove(step)
      for write in writes {
        guard let path = write["path"], let hash = write["hash"] else { throw Failure.damaged }
        state.after[path] = hash == "absent" ? nil : hash
      }
    default: throw Failure.damaged
    }
  }

  private func append(_ fields: [String: Any]) throws {
    var entry = fields
    entry["v"] = 1
    var line: Data
    do {
      line = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])
    } catch {
      throw Failure.unwritable(error.localizedDescription)
    }
    line.append(UInt8(ascii: "\n"))
    let written = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    guard written == line.count, fsync(descriptor) == 0 else {
      throw Failure.unwritable(Self.reason())
    }
    try apply(entry)
  }
}
