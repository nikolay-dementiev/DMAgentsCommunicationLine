import CommunicationLineDomain
import CommunicationLineWire
import Foundation

/// The runner's side of the protocol, with the token of the program that starts agents.
public struct ServiceStartClient: StartService {
  private let connection: any ServiceConnection
  private let token: String

  private let patience: TimeInterval

  /// `patience` is how long one call may take before the service counts as away.
  public init(connection: any ServiceConnection, token: String, patience: TimeInterval = 30) {
    self.connection = connection
    self.token = token
    self.patience = patience
  }

  public func pending() throws -> [PendingAgent] {
    var agents: [PendingAgent] = []
    var arguments: [String: WireValue] = [:]
    var cursors: Set<String> = []
    while true {
      let page = try answer("start.waiting", arguments)
      guard case .array(let rows)? = page["agents"] else { throw StartServiceError.unreadable }
      agents += try rows.map(Self.pendingAgent)
      guard case .string(let next)? = page["next"] else { return agents }
      // A cursor that comes again would keep the runner in one look for ever.
      guard cursors.insert(next).inserted else { throw StartServiceError.unreadable }
      arguments["after"] = .string(next)
    }
  }

  public func latestStarts() throws -> [PastStartSummary] {
    var starts: [PastStartSummary] = []
    var arguments: [String: WireValue] = ["latest": .bool(true)]
    var last: Int64?
    while true {
      let page = try answer("start.list", arguments)
      guard case .array(let rows)? = page["starts"] else { throw StartServiceError.unreadable }
      starts += try rows.map(Self.start)
      guard case .integer(let next)? = page["next"] else { return starts }
      if let last, next >= last { throw StartServiceError.unreadable }
      last = next
      arguments["after"] = .integer(next)
    }
  }

  public func reserve(agent: PrincipalID, kind: StartKind, sessionID: String) throws
    -> ReserveAnswer
  {
    let fields = try answer(
      "start.reserve",
      [
        "agent": .string(agent.rawValue), "kind": .string(kind.rawValue),
        "session_id": .string(sessionID),
      ])
    if case .integer(let start)? = fields["start"], fields["reason"] == nil {
      return .admitted(start: start)
    }
    guard case .string(let reason)? = fields["reason"] else { throw StartServiceError.unreadable }
    return .refused(reason: reason, retryAt: Self.instant(fields["retry_at_ms"]))
  }

  public func report(start: Int64, posted: Bool) throws {
    _ = try answer(
      "start.report",
      ["start": .integer(start), "result": .string(posted ? "posted" : "not_posted")])
  }

  private func answer(_ operation: String, _ arguments: [String: WireValue]) throws
    -> [String: WireValue]
  {
    let response: WireResponse
    do {
      response = try connection.exchange(
        WireRequest(token: token, operation: operation, arguments: arguments),
        deadline: Date().addingTimeInterval(patience))
    } catch ServiceConnectionError.invalidResponse {
      throw StartServiceError.unreadable
    } catch {
      throw StartServiceError.unreachable
    }
    if let failure = response.failure { throw StartServiceError.refused(failure.code.rawValue) }
    guard case .object(let fields)? = response.result else { throw StartServiceError.unreadable }
    return fields
  }

  private static func instant(_ value: WireValue?) -> Date? {
    guard case .integer(let milliseconds)? = value else { return nil }
    return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
  }

  private static func pendingAgent(_ row: WireValue) throws -> PendingAgent {
    guard case .object(let fields) = row, case .string(let agent)? = fields["principal"],
      case .array(let kinds)? = fields["kinds"], case .integer(let count)? = fields["count"],
      let oldest = instant(fields["oldest_at_ms"])
    else { throw StartServiceError.unreadable }
    let names = kinds.compactMap { kind -> String? in
      guard case .string(let name) = kind else { return nil }
      return name
    }
    return PendingAgent(
      agent: PrincipalID(agent), kinds: names, count: Int(count), oldestAt: oldest)
  }

  private static func start(_ row: WireValue) throws -> PastStartSummary {
    guard case .object(let fields) = row, case .integer(let id)? = fields["start"],
      case .string(let agent)? = fields["agent"],
      let reserved = instant(fields["reserved_at_ms"])
    else { throw StartServiceError.unreadable }
    var outcome: String?
    if case .string(let name)? = fields["outcome"] { outcome = name }
    var left: Int?
    if case .integer(let number)? = fields["left"] { left = Int(number) }
    return PastStartSummary(
      id: id, agent: PrincipalID(agent), reservedAt: reserved,
      postedAt: instant(fields["posted_at_ms"]), activityAt: instant(fields["activity_at_ms"]),
      endedAt: instant(fields["ended_at_ms"]), outcome: outcome, left: left,
      leftOldestAt: instant(fields["left_oldest_at_ms"]))
  }
}

extension StartRunner {
  /// The runner of one store, or nil when another one holds it. `complain` takes what cannot be
  /// written to the log.
  public static func open(
    storeFolder: URL, token: String, now: @escaping () -> Date = { Date() },
    complain: @escaping (String) -> Void,
    starter: (_ log: any StartLogging) -> any Starter
  ) throws -> StartRunner? {
    guard
      let folder = try StartFolder.open(storeFolder: storeFolder, now: now, complain: complain)
    else { return nil }
    let stop = StopFile(storeFolder: storeFolder)
    let socket = storeFolder.appendingPathComponent(ServiceFiles.socketName).path
    return StartRunner(
      service: ServiceStartClient(
        connection: SocketServiceConnection(socketPath: socket), token: token),
      starter: starter(folder),
      files: StartRunnerFiles(
        journal: folder, state: folder, log: folder, isStopped: { stop.isPresent() },
        isCurrent: { folder.holdsItsLock() }),
      now: now)
  }
}
