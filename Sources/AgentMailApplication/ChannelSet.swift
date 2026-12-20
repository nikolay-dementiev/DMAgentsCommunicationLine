import AgentMailDomain

public enum SendError: Error, Equatable, CustomStringConvertible {
  case unknownPeer(String)
  case ambiguousPeer(String, [String])
  case unknownMailID(String)
  case outboxUnavailable(String)

  public var description: String {
    switch self {
    case .unknownPeer(let name): return "unknown recipient: \(name)"
    case .ambiguousPeer(let name, let options):
      return "recipient \(name) is ambiguous: write one of \(options.joined(separator: ", "))"
    case .unknownMailID(let id): return "no outbox record for \(id)"
    case .outboxUnavailable(let reason): return "outbox unavailable: \(reason)"
    }
  }
}

/// The composite over every configured channel.
public struct ChannelSet: Sendable {
  let channels: [any Channel]
  let peers: [Peer]
  let outbox: any Outbox
  let ledger: any Ledger
  let events: any EventLog
  let clock: any WallClock
  let timeout: Duration
  let routeOverride: Mode?
  /// The family of the sending agent; a peer of another family is reached through commline only.
  let family: String?
  /// Times the limit of one call; a test replaces it to end a limit when it has seen the call hang.
  let timer: @Sendable (Duration) async throws -> Void

  public init(
    channels: [any Channel], peers: [Peer], outbox: any Outbox, ledger: any Ledger,
    events: any EventLog, clock: any WallClock, timeout: Duration, routeOverride: Mode? = nil,
    family: String? = nil
  ) {
    self.init(
      channels: channels, peers: peers, outbox: outbox, ledger: ledger, events: events,
      clock: clock, timeout: timeout, routeOverride: routeOverride, family: family,
      timer: { try await Task.sleep(for: $0) })
  }

  package init(
    channels: [any Channel], peers: [Peer], outbox: any Outbox, ledger: any Ledger,
    events: any EventLog, clock: any WallClock, timeout: Duration, routeOverride: Mode? = nil,
    family: String? = nil,
    timer: @escaping @Sendable (Duration) async throws -> Void
  ) {
    self.timer = timer
    self.routeOverride = routeOverride
    self.family = family
    self.channels = channels
    self.peers = peers
    self.outbox = outbox
    self.ledger = ledger
    self.events = events
    self.clock = clock
    self.timeout = timeout
  }

  public func send(
    to name: String, tag: String, subject: String, body: String, mailID: String
  ) async throws -> SendReport {
    let peer = try peer(named: name)
    let mode = isForeign(peer) ? .commline : routeOverride ?? peer.mode ?? .file
    let route = RouteTable.route(for: mode)
    let record = OutboxRecord(
      mailID: mailID, to: name, tag: tag, subject: subject, body: body, route: mode,
      results: Dictionary(uniqueKeysWithValues: route.map { ($0.rawValue, .pending) }),
      createdMs: clock.nowMs())
    try save(record)
    return try await deliver(record, to: peer)
  }

  /// A channel in `refused` is not written now; its reason is reported in place of an attempt and
  /// the record keeps its copy as missing.
  public func resend(mailID: String, refused: [ChannelID: String] = [:]) async throws -> SendReport
  {
    let stored: OutboxRecord?
    do {
      stored = try outbox.load(mailID: mailID)
    } catch {
      throw SendError.outboxUnavailable("\(error)")
    }
    guard let record = stored else { throw SendError.unknownMailID(mailID) }
    return try await deliver(record, to: try peer(named: record.to), refused: refused)
  }

  /// The name is what the sender wrote after `--to`, kept in the outbox record so a resend finds
  /// the same peer again.
  private func peer(named name: String) throws -> Peer {
    switch Peer.resolve(name, among: peers) {
    case .found(let peer): return peer
    case .unknown: throw SendError.unknownPeer(name)
    case .ambiguous(let options): throw SendError.ambiguousPeer(name, options)
    }
  }

  private func isForeign(_ peer: Peer) -> Bool {
    family != nil && peer.family != nil && peer.family != family
  }

  // MARK: - Delivery

  private func deliver(
    _ start: OutboxRecord, to peer: Peer, refused: [ChannelID: String] = [:]
  ) async throws -> SendReport {
    var record = start
    let configured = Set(channels.map(\.id))
    let foreign = isForeign(peer)
    let route = foreign ? [ChannelID.commline] : RouteTable.route(for: record.route)
    var results: [ChannelResult] = []

    for id in route {
      results.append(
        try await attempt(id, role: .route, record: &record, peer: peer, refused: refused))
    }
    if !foreign, !results.contains(where: { $0.outcome.isDelivered }) {
      for id in RouteTable.failover(for: peer, route: route, configured: configured) {
        let result = try await attempt(
          id, role: .failover, record: &record, peer: peer, refused: refused)
        results.append(result)
        if case .skipped = result.outcome { continue }
        events.record(Event(kind: "failover", channel: id, mailID: record.mailID))
      }
    }
    let report = SendReport(results: results)
    if report.outcome == .partial {
      events.record(
        Event(kind: "partial_delivery", detail: summary(results), mailID: record.mailID))
    }
    return report
  }

  private func attempt(
    _ id: ChannelID, role: ChannelResult.Role, record: inout OutboxRecord, peer: Peer,
    refused: [ChannelID: String]
  ) async throws -> ChannelResult {
    if record.results[id.rawValue] == .delivered {
      return ChannelResult(channel: id, role: role, outcome: .alreadyThere)
    }
    if let reason = refused[id] {
      return ChannelResult(channel: id, role: role, outcome: .skipped(reason))
    }
    guard let channel = channels.first(where: { $0.id == id }) else {
      record.results[id.rawValue] = .failed
      try save(record)
      return ChannelResult(channel: id, role: role, outcome: .skipped("channel not configured"))
    }
    let mail = OutgoingMail(
      mailID: record.mailID, tag: record.tag, subject: record.subject, body: record.body,
      route: record.route)
    let outcome: ChannelResult.Outcome
    do {
      let delivery = try await ChannelTimeout.run(within: timeout, sleep: timer) {
        try await channel.deliver(mail, to: peer)
      }
      outcome = delivery == .delivered ? .delivered : .alreadyThere
      record.results[id.rawValue] = .delivered
    } catch is CancellationError {
      // The caller gave up: what the channel did is unknown, so the record stays as it was and
      // resend repeats the attempt (the Mail-Id keeps a repeat from duplicating).
      throw CancellationError()
    } catch {
      outcome = .failed("\(error)")
      record.results[id.rawValue] = .failed
    }
    saveAfterAttempt(record)
    events.record(
      Event(
        kind: "send", channel: id, detail: outcome.isDelivered ? "delivered" : "\(outcome)",
        mailID: record.mailID))
    return ChannelResult(channel: id, role: role, outcome: outcome)
  }

  /// The channel call is already done, so a failing save must not turn a delivery into a failed
  /// send. The stale record is reported through the event log; resend repeats safely.
  private func saveAfterAttempt(_ record: OutboxRecord) {
    do {
      try outbox.save(record)
    } catch {
      events.record(
        Event(kind: "outbox_save_failed", detail: "\(error)", mailID: record.mailID))
    }
  }

  private func save(_ record: OutboxRecord) throws {
    do {
      try outbox.save(record)
    } catch {
      throw SendError.outboxUnavailable("\(error)")
    }
  }

  private func summary(_ results: [ChannelResult]) -> String {
    results.map { "\($0.channel.rawValue)=\($0.outcome.isDelivered ? "ok" : "failed")" }
      .joined(separator: " ")
  }
}
