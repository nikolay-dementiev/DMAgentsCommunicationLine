import CommunicationLineDomain
import Darwin
import Foundation

/// The file the runner writes and the other programs of the account read.
struct StartStateDocument: Codable {
  struct Agent: Codable {
    let state: String
    let reason: String?
  }

  let version: Int
  let writtenAtMilliseconds: Int64
  let stopped: Bool
  /// Nil when the runner does not know.
  let agents: [String: Agent]?

  enum CodingKeys: String, CodingKey {
    case version, stopped, agents
    case writtenAtMilliseconds = "written_at_ms"
  }

  init(_ states: [PrincipalID: AgentStatus]?, stopped: Bool, at: Date) {
    version = 1
    writtenAtMilliseconds = Int64(at.timeIntervalSince1970 * 1000)
    self.stopped = stopped
    agents = states.map { states in
      Dictionary(
        uniqueKeysWithValues: states.map {
          ($0.key.rawValue, Agent(state: $0.value.state.rawValue, reason: $0.value.reason))
        })
    }
  }

  /// Nil when there is no such file. A link is not followed.
  static func contents(of path: String) throws -> Data? {
    let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    if descriptor < 0 {
      let code = errno
      if code == ENOENT { return nil }
      throw StartFileError("open", path, code)
    }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var status = stat()
    guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
      throw StartFileError("read", path, EFTYPE)
    }
    return try handle.read(upToCount: StartFolder.logLimit) ?? Data()
  }
}

/// How a reader sees the state file.
public enum StartStateReading {
  /// A file older than this says nothing about now.
  public static let fresh: TimeInterval = 60

  public struct Snapshot: Equatable, Sendable {
    /// Nil when the file says nothing about now; every agent is then unknown.
    public let agents: [PrincipalID: AgentStatus]?
    public let stopped: Bool

    /// An agent the runner does not list has nothing it will act on, so nobody is to wait for it.
    public func status(of agent: PrincipalID) -> AgentStatus {
      guard let agents else { return AgentStatus(.unknown) }
      return agents[agent] ?? AgentStatus(.off)
    }
  }

  /// Nil when there is no state file. A file that cannot be read is thrown.
  public static func read(storeFolder: URL, now: Date) throws -> Snapshot? {
    let path = storeFolder.appendingPathComponent(StartFolder.name)
      .appendingPathComponent("state.json").path
    guard let data = try StartStateDocument.contents(of: path) else { return nil }
    let document = try JSONDecoder().decode(StartStateDocument.self, from: data)
    let age = now.timeIntervalSince1970 - Double(document.writtenAtMilliseconds) / 1000
    // A time far ahead of the reader's clock says as little as an old one.
    guard document.version == 1, abs(age) <= fresh, let written = document.agents else {
      return Snapshot(agents: nil, stopped: document.stopped)
    }
    let agents = written.map { id, agent in
      // A state of a later runner is a hold until it is known.
      (
        PrincipalID(id),
        AgentStatus(AgentStartState(rawValue: agent.state) ?? .held, agent.reason)
      )
    }
    return Snapshot(
      agents: Dictionary(uniqueKeysWithValues: agents), stopped: document.stopped)
  }
}
