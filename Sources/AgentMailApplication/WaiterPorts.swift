import AgentMailDomain

public enum WaitResult: Sendable, Equatable {
  case mail
  case timedOut
}

public enum WaitFailure: Error, Equatable, CustomStringConvertible {
  /// Nothing is listening yet; a restart of the service is expected to fix it.
  case unreachable(String)
  /// Waiting again would fail the same way (refused token, not installed, protocol error).
  case terminal(String)

  public var description: String {
    switch self {
    case .unreachable(let reason), .terminal(let reason): return reason
    }
  }
}

/// A channel that can park a call until mail arrives (commline's `wait`).
public protocol MailWaitSource: Sendable {
  var channel: ChannelID { get }
  /// Returns when mail is pending or the limit passes. Cancelling the caller stops the wait.
  func wait(timeout: Duration) async throws -> WaitResult
  func probe() async throws
}

/// Held for the life of a waiter; the kernel drops it when the process dies.
public protocol WaiterLease: AnyObject, Sendable {
  func release()
}

public protocol WaiterLock: Sendable {
  /// `nil` when another waiter holds it.
  func acquire() throws -> (any WaiterLease)?
}

public struct ChannelHealth: Sendable, Equatable, Codable {
  public var degradedSinceMs: Int64
  /// The one wake for this failure has been delivered; later waiters stay quiet.
  public var wakeReported: Bool
  public var lastProbeMs: Int64?
  public var reason: String

  public init(degradedSinceMs: Int64, wakeReported: Bool, lastProbeMs: Int64?, reason: String) {
    self.degradedSinceMs = degradedSinceMs
    self.wakeReported = wakeReported
    self.lastProbeMs = lastProbeMs
    self.reason = reason
  }
}

public protocol ChannelStateStore: Sendable {
  func health(of channel: ChannelID) throws -> ChannelHealth?
  /// `nil` clears the mark.
  func set(_ health: ChannelHealth?, for channel: ChannelID) throws
}

public struct WaiterTimings: Sendable, Equatable {
  public var pollInterval: Duration
  public var mailWaitTimeout: Duration
  public var retryInterval: Duration
  public var unreachableLimit: Duration
  public var probeInterval: Duration
  public var spinGuard: Duration

  public init(
    pollInterval: Duration = .seconds(10), mailWaitTimeout: Duration = .seconds(30),
    retryInterval: Duration = .seconds(5), unreachableLimit: Duration = .seconds(120),
    probeInterval: Duration = .seconds(60), spinGuard: Duration = .seconds(10)
  ) {
    self.pollInterval = pollInterval
    self.mailWaitTimeout = mailWaitTimeout
    self.retryInterval = retryInterval
    self.unreachableLimit = unreachableLimit
    self.probeInterval = probeInterval
    self.spinGuard = spinGuard
  }
}

public enum WaitOutcome: Sendable, Equatable {
  case mail(MergedItem)
  case channelFailure(ChannelID, String)
  case alreadyWaiting

  public var exitStatus: ExitStatus {
    switch self {
    case .mail: return .ok
    case .channelFailure: return .channelFailure
    case .alreadyWaiting: return .alreadyWaiting
    }
  }
}
