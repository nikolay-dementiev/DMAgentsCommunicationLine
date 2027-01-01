import CommunicationLineDomain
import CryptoKit
import Darwin
import Foundation

/// How the last turn of a session ended. A session whose turn runs, or that had none, has no end.
public enum TurnEnd: String, Codable, Sendable { case finished, interrupted, failed }

public enum BackgroundWork: String, Codable, CaseIterable, Sendable { case none, some, unknown }

public enum PermissionChecks: String, Codable, CaseIterable, Sendable {
  case asked, skipped, unknown
}

/// What one client session of an agent last said, with what the starter needs to reach it.
public struct SessionRecord: Equatable, Sendable {
  public let agent: PrincipalID
  /// The number of the consent that was in force when this was written.
  public let consent: Int
  public let sessionID: String
  public let process: ClientProcess
  public let turn: TurnState
  public let end: TurnEnd?
  public let since: Date
  public let background: BackgroundWork
  public let permissions: PermissionChecks
  /// The address of the session's inbox socket, when its client has one.
  public let inbox: String?

  public init(
    agent: PrincipalID, consent: Int, sessionID: String, process: ClientProcess, turn: TurnState,
    end: TurnEnd?, since: Date, background: BackgroundWork, permissions: PermissionChecks,
    inbox: String?
  ) {
    self.agent = agent
    self.consent = consent
    self.sessionID = sessionID
    self.process = process
    self.turn = turn
    self.end = end
    self.since = since
    self.background = background
    self.permissions = permissions
    self.inbox = inbox
  }
}

/// Which file on the disk a name stood for when it was read.
struct FileIdentity: Equatable, Sendable {
  let device: dev_t
  let inode: ino_t

  init(_ status: stat) {
    device = status.st_dev
    inode = status.st_ino
  }
}

public struct SessionListing: Equatable, Sendable {
  public let records: [SessionRecord]
  /// Names of files that are no record of ours: a link, a file others can read, broken content.
  public let unusable: [String]

  /// By file name, for what was read from a disk.
  var identities: [String: FileIdentity] = [:]

  public init(records: [SessionRecord], unusable: [String]) {
    self.records = records
    self.unusable = unusable
  }

  public static func == (left: Self, right: Self) -> Bool {
    left.records == right.records && left.unusable == right.unusable
  }
}

/// The folder of the session files inside the store folder. It takes no lock: each file is written
/// by the hook of its own session and replaced in one step.
public struct SessionFiles: Sendable {
  public static let folderName = "sessions"
  private static let limit = 1 << 16

  private let start: String
  private let folder: String

  public init(storeFolder: URL) {
    start = storeFolder.appendingPathComponent(StartFolder.name, isDirectory: true).path
    folder = start + "/" + Self.folderName
  }

  /// One process holds one session: other files of the same process are removed.
  public func write(_ record: SessionRecord) throws {
    try PrivateFiles.makeFolder(start)
    try PrivateFiles.makeFolder(folder)
    let name = Self.name(of: record.sessionID)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    // Two hooks of one session may run at once, so the temporary name is the writer's own.
    try PrivateFiles.replace(
      name, in: folder, with: try encoder.encode(Document(record)),
      temporarySuffix: ".\(getpid()).new")
    for found in try entries().records
    where found.name != name && found.record.process == record.process {
      try PrivateFiles.remove(found.name, in: folder)
    }
  }

  public func remove(sessionID: String) throws {
    guard try exists() else { return }
    try PrivateFiles.remove(Self.name(of: sessionID), in: folder)
  }

  /// Also takes the half-written files of the agent, and those that name nobody and whose writer
  /// is gone.
  public func removeAll(of agent: PrincipalID) throws {
    for found in try entries().records where found.record.agent == agent {
      try PrivateFiles.remove(found.name, in: folder)
    }
    for (name, writer) in try temporaries() {
      let record: SessionRecord?
      // A file that cannot be read names nobody.
      do { record = try read(name)?.record } catch { record = nil }
      if record?.agent == agent || (record == nil && Self.isGone(writer)) {
        try PrivateFiles.remove(name, in: folder)
      }
    }
  }

  /// A hook that was killed between writing and renaming leaves its file, address and all.
  public func removeLeftovers() throws {
    for (name, writer) in try temporaries() where Self.isGone(writer) {
      try PrivateFiles.remove(name, in: folder)
    }
  }

  /// Nothing is removed when the session wrote again after it was read.
  public func remove(_ record: SessionRecord, readIn listing: SessionListing) throws {
    try removeUnchanged(Self.name(of: record.sessionID), readIn: listing)
  }

  /// Removes the files that a listing named as unusable.
  public func discard(_ listing: SessionListing) throws {
    for name in listing.unusable { try removeUnchanged(name, readIn: listing) }
  }

  /// The system has no removal by identity, so a file renamed into place after this look is still
  /// removed. That errs on the safe side: the session is unknown until its next event, and an
  /// unknown session is not woken.
  private func removeUnchanged(_ name: String, readIn listing: SessionListing) throws {
    var status = stat()
    let path = folder + "/" + name
    if lstat(path, &status) != 0 {
      if errno == ENOENT { return }
      throw StartFileError("check", path, errno)
    }
    guard listing.identities[name] == FileIdentity(status) else { return }
    try PrivateFiles.remove(name, in: folder)
  }

  /// The half-written files, each with the process that was writing it.
  private func temporaries() throws -> [(name: String, writer: pid_t)] {
    guard try exists() else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: folder).compactMap { name in
      let parts = name.split(separator: ".")
      guard parts.count == 4, parts[1] == "json", parts[3] == "new", let writer = pid_t(parts[2])
      else { return nil }
      return (name, writer)
    }
  }

  private static func isGone(_ process: pid_t) -> Bool {
    kill(process, 0) != 0 && errno == ESRCH
  }

  public func listing() throws -> SessionListing {
    let found = try entries()
    var listing = SessionListing(records: found.records.map(\.record), unusable: found.unusable)
    for entry in found.records { listing.identities[entry.name] = entry.identity }
    for name in found.unusable {
      var status = stat()
      if lstat(folder + "/" + name, &status) == 0 {
        listing.identities[name] = FileIdentity(status)
      }
    }
    return listing
  }

  private static func name(of sessionID: String) -> String {
    SHA256.hash(data: Data(sessionID.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
  }

  /// False when there is no folder. A link in the place of one of the two folders is refused.
  private func exists() throws -> Bool {
    for path in [start, folder] {
      var status = stat()
      if lstat(path, &status) != 0 {
        if errno == ENOENT { return false }
        throw StartFileError("check", path, errno)
      }
      guard status.st_mode & S_IFMT == S_IFDIR else {
        throw StartFileError("use as a folder", path, ENOTDIR)
      }
    }
    return true
  }

  private struct Entry {
    let name: String
    let record: SessionRecord
    let identity: FileIdentity
  }

  private func entries() throws -> (records: [Entry], unusable: [String]) {
    var records: [Entry] = []
    var unusable: [String] = []
    guard try exists() else { return (records, unusable) }
    for name in try FileManager.default.contentsOfDirectory(atPath: folder).sorted()
    where name.hasSuffix(".json") {
      do {
        guard let found = try read(name) else { continue }
        records.append(Entry(name: name, record: found.record, identity: found.identity))
      } catch {
        unusable.append(name)
      }
    }
    return (records, unusable)
  }

  /// Nil when the file went away while the folder was read.
  private func read(_ name: String) throws -> (record: SessionRecord, identity: FileIdentity)? {
    let path = folder + "/" + name
    let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    if descriptor < 0 {
      let code = errno
      if code == ENOENT { return nil }
      throw StartFileError("open", path, code)
    }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var status = stat()
    guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
      status.st_uid == geteuid(), status.st_mode & 0o077 == 0
    else { throw StartFileError("trust", path, EPERM) }
    let data = try handle.read(upToCount: Self.limit) ?? Data()
    guard let record = try JSONDecoder().decode(Document.self, from: data).record else {
      throw StartFileError("read", path, EFTYPE)
    }
    return (record, FileIdentity(status))
  }

  private struct Document: Codable {
    let version: Int
    let agent: String
    let consent: Int
    let sessionID: String
    let pid: Int32
    let processStartMilliseconds: Int64
    let turn: String
    let end: TurnEnd?
    let sinceMilliseconds: Int64
    let background: BackgroundWork
    let permissions: PermissionChecks
    let inbox: String?

    enum CodingKeys: String, CodingKey {
      case version, agent, consent, pid, turn, end, background, permissions, inbox
      case sessionID = "session_id"
      case processStartMilliseconds = "process_start_ms"
      case sinceMilliseconds = "since_ms"
    }

    init(_ record: SessionRecord) {
      version = 1
      agent = record.agent.rawValue
      consent = record.consent
      sessionID = record.sessionID
      pid = record.process.id
      processStartMilliseconds = record.process.startMilliseconds
      turn = record.turn.rawValue
      end = record.end
      sinceMilliseconds = Int64(record.since.timeIntervalSince1970 * 1000)
      background = record.background
      permissions = record.permissions
      inbox = record.inbox
    }

    var record: SessionRecord? {
      guard version == 1, let turn = TurnState(rawValue: turn) else { return nil }
      return SessionRecord(
        agent: PrincipalID(agent), consent: consent, sessionID: sessionID,
        process: ClientProcess(id: pid, startMilliseconds: processStartMilliseconds), turn: turn,
        end: end, since: Date(timeIntervalSince1970: Double(sinceMilliseconds) / 1000),
        background: background, permissions: permissions, inbox: inbox)
    }
  }
}
