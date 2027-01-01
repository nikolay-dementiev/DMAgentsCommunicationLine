import CommunicationLineDomain
import Darwin
import Foundation

/// One agent a person switched on.
public struct Consent: Equatable, Sendable {
  public let agent: PrincipalID
  /// New at every consent and never used again, so that an old session file says nothing.
  public let number: Int
  /// The rights that switching on made, `family:<name>` or `principal:<id>`: switching off takes
  /// back these and no others.
  public let madeRules: [String]

  public init(agent: PrincipalID, number: Int, madeRules: [String]) {
    self.agent = agent
    self.number = number
    self.madeRules = madeRules
  }
}

/// The consents of a store. Readers take no lock: the file is replaced in one step. Writers hold
/// one, so that two of them lose nothing.
public struct ConsentStore: Sendable {
  public static let fileName = "consent.json"
  private static let limit = 1 << 20

  private let folder: String

  public init(storeFolder: URL) {
    folder = storeFolder.appendingPathComponent(StartFolder.name, isDirectory: true).path
  }

  public func entries() throws -> [Consent] {
    try load().agents.filter { $0.off != true }.map(\.consent)
  }

  /// Every record, also of an agent that was switched off and still has something to take back.
  public func records() throws -> [Consent] {
    try load().agents.map(\.consent)
  }

  public func entry(of agent: PrincipalID) throws -> Consent? {
    try entries().first { $0.agent == agent }
  }

  /// The rights an earlier consent of the agent made stay in the new one.
  @discardableResult
  public func add(_ agent: PrincipalID, madeRules: [String]) throws -> Consent {
    try change { document in
      let earlier = document.agents.first { $0.agent == agent.rawValue }?.madeRules ?? []
      document.last += 1
      let entry = Entry(
        agent: agent.rawValue, number: document.last,
        madeRules: earlier + madeRules.filter { !earlier.contains($0) })
      document.agents.removeAll { $0.agent == agent.rawValue }
      document.agents.append(entry)
      return entry.consent
    }
  }

  /// Switches the agent off at once and keeps what it made. Nil when there is no record of it.
  @discardableResult
  public func switchOff(_ agent: PrincipalID) throws -> Consent? {
    try change { document in
      guard let index = document.agents.firstIndex(where: { $0.agent == agent.rawValue }) else {
        return nil
      }
      document.agents[index].off = true
      return document.agents[index].consent
    }
  }

  /// Drops the record of an agent, once nothing is left to take back.
  public func forget(_ agent: PrincipalID) throws {
    try change { document in document.agents.removeAll { $0.agent == agent.rawValue } }
  }

  private func change<Result>(_ edit: (inout Document) -> Result) throws -> Result {
    try PrivateFiles.makeFolder(folder)
    let path = folder + "/consent.lock"
    let lock = Darwin.open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard lock >= 0 else { throw StartFileError("open", path, errno) }
    defer { close(lock) }
    guard flock(lock, LOCK_EX) == 0 else { throw StartFileError("lock", path, errno) }
    // Unlocked by name: a child process between its fork and its exec still holds the descriptor.
    defer { flock(lock, LOCK_UN) }
    var document = try load()
    let result = edit(&document)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    try PrivateFiles.replace(Self.fileName, in: folder, with: try encoder.encode(document))
    return result
  }

  private func load() throws -> Document {
    let path = folder + "/" + Self.fileName
    let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    if descriptor < 0 {
      let code = errno
      if code == ENOENT { return Document(version: 1, last: 0, agents: []) }
      throw StartFileError("open", path, code)
    }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var status = stat()
    guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
      status.st_uid == geteuid(), status.st_mode & 0o077 == 0
    else { throw StartFileError("trust", path, EPERM) }
    let data = try handle.read(upToCount: Self.limit) ?? Data()
    let document = try JSONDecoder().decode(Document.self, from: data)
    guard document.version == 1 else { throw StartFileError("read", path, EFTYPE) }
    return document
  }

  private struct Document: Codable {
    let version: Int
    /// The highest number ever given.
    var last: Int
    var agents: [Entry]
  }

  private struct Entry: Codable {
    let agent: String
    let number: Int
    let madeRules: [String]
    /// Switched off, and not everything it made is taken back yet.
    var off: Bool? = nil

    enum CodingKeys: String, CodingKey {
      case off
      case agent
      case number = "consent"
      case madeRules = "made_rules"
    }

    var consent: Consent {
      Consent(agent: PrincipalID(agent), number: number, madeRules: madeRules)
    }
  }
}

/// The token of the program that wakes sessions, in the folder of the runner.
public struct StarterTokenFile: Sendable {
  private let folder: String
  private var path: String { folder + "/" + StarterProgram.tokenName }

  public init(storeFolder: URL) {
    folder = storeFolder.appendingPathComponent(StartFolder.name, isDirectory: true).path
  }

  public var exists: Bool {
    var status = stat()
    return lstat(path, &status) == 0
  }

  public func write(_ token: String) throws {
    try PrivateFiles.makeFolder(folder)
    try PrivateFiles.replace(StarterProgram.tokenName, in: folder, with: Data((token + "\n").utf8))
  }

  public func remove() throws {
    guard exists else { return }
    try PrivateFiles.remove(StarterProgram.tokenName, in: folder)
  }
}
