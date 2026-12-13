import AgentMailDomain

/// `wait`: returns when an unhandled item exists, a channel failed for good, or another waiter runs.
public struct Waiter: Sendable {
  private typealias ChildResult = Result<WaitResult, Error>

  private let set: ChannelSet
  private let source: (any MailWaitSource)?
  private let lock: any WaiterLock
  private let state: any ChannelStateStore
  private let events: any EventLog
  private let clock: any WallClock
  private let timings: WaiterTimings
  private let timekeeper: any WaiterTimekeeper

  public init(
    set: ChannelSet, source: (any MailWaitSource)?, lock: any WaiterLock,
    state: any ChannelStateStore, events: any EventLog, clock: any WallClock,
    timings: WaiterTimings, timekeeper: any WaiterTimekeeper = SystemWaiterTimekeeper()
  ) {
    self.set = set
    self.source = source
    self.lock = lock
    self.state = state
    self.events = events
    self.clock = clock
    self.timings = timings
    self.timekeeper = timekeeper
  }

  public func run() async throws -> WaitOutcome {
    guard let lease = try lock.acquire() else { return .alreadyWaiting }
    defer { lease.release() }
    var child: Task<ChildResult, Never>?
    let outcome: WaitOutcome
    do {
      outcome = try await loop(child: &child)
    } catch {
      await stop(child)
      throw error
    }
    await stop(child)
    return outcome
  }

  // MARK: - Loop

  private func loop(child: inout Task<ChildResult, Never>?) async throws -> WaitOutcome {
    var unreachableSince: Duration?
    var lastProbe: Duration?
    var justWoken = false
    var degradedSince: [ChannelID: Duration] = [:]

    while true {
      try Task.checkCancellation()
      let report = try await set.inbox()
      if let item = report.items.first { return .mail(item) }
      if let outcome = try observeDegraded(report, since: &degradedSince) {
        return outcome
      }
      if justWoken {
        justWoken = false
        try await timekeeper.sleep(for: timings.spinGuard)
        continue
      }
      guard let source else {
        try await timekeeper.sleep(for: timings.pollInterval)
        continue
      }
      if let health = try state.health(of: source.channel), health.wakeReported {
        let now = timekeeper.now()
        if lastProbe == nil || now - (lastProbe ?? now) >= timings.probeInterval {
          lastProbe = now
          if await probeSucceeds(source) { continue }
        }
        try await timekeeper.sleep(for: timings.pollInterval)
        continue
      }

      if child == nil {
        let wait = timings.mailWaitTimeout
        child = Task {
          do { return .success(try await source.wait(timeout: wait)) } catch {
            return .failure(error)
          }
        }
      }
      guard let running = child else { continue }
      let result: ChildResult
      do {
        result = try await ChannelTimeout.run(
          within: timings.pollInterval, sleep: timekeeper.sleep(for:)
        ) { await running.value }
      } catch is ChannelTimeout.TimedOut {
        continue
      }
      child = nil
      switch result {
      case .success(.mail):
        unreachableSince = nil
        justWoken = true
      case .success(.timedOut):
        unreachableSince = nil
      case .failure(let error as CancellationError):
        throw error
      case .failure(WaitFailure.unreachable(let reason)):
        let since = unreachableSince ?? timekeeper.now()
        unreachableSince = since
        if timekeeper.now() - since >= timings.unreachableLimit {
          return wake(
            source.channel, reason: "\(reason), unreachable for \(timings.unreachableLimit)")
        }
        try await timekeeper.sleep(for: timings.retryInterval)
      case .failure(WaitFailure.terminal(let reason)):
        return wake(source.channel, reason: reason)
      case .failure(let error):
        return wake(source.channel, reason: "\(error)")
      }
    }
  }

  // MARK: - Steps

  /// A channel that stays degraded in the inbox is a failure the waiter must report once, the way
  /// a terminal failure of the commline child is. A healthy answer drops an old mark again,
  /// except for the commline channel, whose mark belongs to the child and its probe.
  private func observeDegraded(
    _ report: InboxReport, since: inout [ChannelID: Duration]
  ) throws -> WaitOutcome? {
    var failing: [ChannelID: String] = [:]
    for entry in report.degraded {
      if let channel = entry.channel, failing[channel] == nil { failing[channel] = entry.reason }
    }
    let now = timekeeper.now()
    for channel in ChannelID.allCases {
      guard let reason = failing[channel] else {
        since[channel] = nil
        if channel != source?.channel, try state.health(of: channel) != nil {
          try state.set(nil, for: channel)
        }
        continue
      }
      let first = since[channel] ?? now
      since[channel] = first
      if now - first >= timings.unreachableLimit,
        try state.health(of: channel)?.wakeReported != true
      {
        return wake(channel, reason: "\(reason), degraded for \(timings.unreachableLimit)")
      }
    }
    return nil
  }

  /// A good probe clears the mark so the next loop starts a child again.
  private func probeSucceeds(_ source: any MailWaitSource) async -> Bool {
    do {
      try await source.probe()
    } catch {
      noteFailedProbe(source.channel, error)
      return false
    }
    do {
      try state.set(nil, for: source.channel)
      return true
    } catch {
      noteStateNotSaved(source.channel, error)
      return false
    }
  }

  private func noteFailedProbe(_ channel: ChannelID, _ error: Error) {
    do {
      guard var health = try state.health(of: channel) else { return }
      health.lastProbeMs = clock.nowMs()
      health.reason = "\(error)"
      try state.set(health, for: channel)
    } catch {
      noteStateNotSaved(channel, error)
    }
  }

  private func noteStateNotSaved(_ channel: ChannelID, _ error: Error) {
    events.record(
      Event(kind: "degraded", channel: channel, detail: "channel state not saved: \(error)"))
  }

  private func wake(_ channel: ChannelID, reason: String) -> WaitOutcome {
    let health = ChannelHealth(
      degradedSinceMs: clock.nowMs(), wakeReported: true, lastProbeMs: nil, reason: reason)
    do {
      try state.set(health, for: channel)
    } catch {
      noteStateNotSaved(channel, error)
    }
    events.record(Event(kind: "wake_channel_failure", channel: channel, detail: reason))
    return .channelFailure(channel, reason)
  }

  /// Cancels the child and waits until its process is gone, so none outlives the waiter.
  private func stop(_ child: Task<ChildResult, Never>?) async {
    child?.cancel()
    _ = await child?.value
  }
}
