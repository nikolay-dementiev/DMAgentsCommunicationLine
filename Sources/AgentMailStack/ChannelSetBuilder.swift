import AgentMailCommlineChannel
import AgentMailFileChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import Foundation

/// The channels, ledger and set that one agent's settings document describes. The facade and the
/// switch kit both build them here, so the kit reads mail exactly the way the facade does.
public struct ChannelStack: Sendable {
  public let set: ChannelSet
  public let ledger: JSONLLedger
  /// Kept apart from `set` because the waiter and the reconciliation talk to commline directly.
  public let commline: CommlineChannel?
}

public struct ChannelSetBuilder: Sendable {
  private let runner: any ProcessRunner
  private let timeout: Duration
  private let commlinePageLimit: Int?
  private let strictCursor: Bool
  private let complain: @Sendable (String) -> Void

  public init(
    runner: any ProcessRunner, timeout: Duration, commlinePageLimit: Int? = nil,
    strictCursor: Bool = false, complain: @escaping @Sendable (String) -> Void
  ) {
    self.runner = runner
    self.timeout = timeout
    self.commlinePageLimit = commlinePageLimit
    self.strictCursor = strictCursor
    self.complain = complain
  }

  public func build(
    settings: AgentSettings, events: any EventLog, routeOverride: Mode?
  ) -> ChannelStack {
    var channels: [any Channel] = []
    var commline: CommlineChannel?
    if let file = settings.file {
      let seconds = Double(max(1, timeout.components.seconds))
      channels.append(
        FileMailboxChannel(
          config: file, peers: settings.peers.filter { !settings.isForeign($0) },
          senderID: settings.commline?.principalID,
          timeZone: .current, now: { Date() },
          lockTimeout: seconds, strictCursor: strictCursor, complain: complain))
    }
    if let config = settings.commline {
      let channel = CommlineChannel(
        config: config, peers: settings.peers, runner: CommlineBinaryGuard(inner: runner),
        timeout: timeout, pageLimit: commlinePageLimit)
      channels.append(channel)
      commline = channel
    }
    let ledger = JSONLLedger(
      path: "\(settings.stateDir)/ledger.jsonl", lockPath: "\(settings.stateDir)/ledger.lock")
    let set = ChannelSet(
      channels: channels, peers: settings.peers,
      outbox: JSONOutbox(directory: "\(settings.stateDir)/outbox"),
      ledger: ledger, events: events, clock: SystemWallClock(), timeout: timeout,
      routeOverride: routeOverride, family: settings.family)
    return ChannelStack(set: set, ledger: ledger, commline: commline)
  }
}
