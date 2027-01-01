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

public struct SessionListing: Equatable, Sendable {
  public let records: [SessionRecord]
  /// Names of files that are no record of ours: a link, a file others can read, broken content.
  public let unusable: [String]

  public init(records: [SessionRecord], unusable: [String]) {
    self.records = records
    self.unusable = unusable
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
    for (other, found) in try entries().records
    where other != name && found.process == record.process {
      try PrivateFiles.remove(other, in: folder)
    }
  }

  public func remove(sessionID: String) throws {
    guard try exists() else { return }
    try PrivateFiles.remove(Self.name(of: sessionID), in: folder)
  }

  public func removeAll(of agent: PrincipalID) throws {
    for (name, record) in try entries().records where record.agent == agent {
      try PrivateFiles.remove(name, in: folder)
    }
  }

  public func removeLeftovers() throws {}

  public func remove(_ record: SessionRecord, readIn listing: SessionListing) throws {
    try remove(sessionID: record.sessionID)
  }

  /// Removes the files that a listing named as unusable.
  public func discard(_ listing: SessionListing) throws {
    for name in listing.unusable { try PrivateFiles.remove(name, in: folder) }
  }

  public func listing() throws -> SessionListing {
    let found = try entries()
    return SessionListing(records: found.records.map(\.record), unusable: found.unusable)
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

  private func entries() throws -> (
    records: [(name: String, record: SessionRecord)], unusable: [String]
  ) {
    var records: [(name: String, record: SessionRecord)] = []
    var unusable: [String] = []
    guard try exists() else { return (records, unusable) }
    for name in try FileManager.default.contentsOfDirectory(atPath: folder).sorted()
    where name.hasSuffix(".json") {
      do {
        guard let record = try read(name) else { continue }
        records.append((name, record))
      } catch {
        unusable.append(name)
      }
    }
    return (records, unusable)
  }

  /// Nil when the file went away while the folder was read.
  private func read(_ name: String) throws -> SessionRecord? {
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
    return record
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
