import AgentMailDomain

extension ChannelSet {
  public func inbox() async throws -> InboxReport {
    _ = await reconcile()
    let gathered = await gatherPending()
    let snapshot = ledger.snapshot()
    let items = ItemMerger.merge(gathered.copies).filter { !snapshot.contains($0.key) }
    var degraded = gathered.degraded
    if let reason = snapshot.unreadableReason {
      degraded.append(Degradation(channel: nil, reason: reason))
    } else if snapshot.unreadableLines > 0 {
      degraded.append(
        Degradation(channel: nil, reason: "ledger: \(snapshot.unreadableLines) unreadable lines"))
    }
    record(degraded)
    for item in items where item.conflict {
      events.record(Event(kind: "conflict", mailID: item.key.value))
    }
    return InboxReport(items: items, degraded: degraded, unreachable: gathered.answered == 0)
  }

  public func read(_ text: String) async throws -> ReadReport {
    let key = try parse(text)
    let gathered = await gatherPending()
    let copies = gathered.copies.filter { $0.key == key }
    guard !copies.isEmpty else { throw missing(key, gathered) }

    let fetched = await readAll(copies)
    guard fetched.copies.contains(where: { $0.body != nil }) else {
      throw ItemError.unavailable(
        "cannot read \(key): " + fetched.degraded.map(\.reason).joined(separator: "; "))
    }
    let degraded = gathered.degraded + fetched.degraded
    record(degraded)
    guard let item = ItemMerger.merge(fetched.copies).first else {
      throw ItemError.unknownKey(text)
    }
    return ReadReport(item: item, degraded: degraded)
  }

  public func acknowledge(_ text: String) async throws -> AckReport {
    let key = try parse(text)
    let gathered = await gatherPending()
    guard gathered.copies.contains(where: { $0.key == key }) else { throw missing(key, gathered) }
    let alreadyHandled = ledger.snapshot().contains(key)
    do {
      try ledger.markHandled(key)
    } catch {
      throw ItemError.ledgerUnavailable("\(error)")
    }
    // The key is added by hand so that an unreadable ledger cannot stop its own copies being acked.
    let handled = LedgerSnapshot(handled: ledger.snapshot().handled.union([key.ledgerValue]))
    let outcome = await acknowledgeCopies(handled)
    return AckReport(
      key: key, alreadyHandled: alreadyHandled, acknowledged: outcome.acknowledged,
      degraded: outcome.degraded)
  }

  /// Acknowledges every copy whose key is already in the ledger. Failures are retried by the
  /// next call, so they are events and not errors.
  @discardableResult
  public func reconcile() async -> [Degradation] {
    let snapshot = ledger.snapshot()
    guard !snapshot.handled.isEmpty else { return [] }
    return await acknowledgeCopies(snapshot).degraded
  }

  // MARK: - Fan-out

  private struct Gathered {
    var copies: [ChannelCopy] = []
    var degraded: [Degradation] = []
    var answered = 0
  }

  private func gatherPending() async -> Gathered {
    let answers = await fanOut { channel in try await channel.pending() }
    var gathered = Gathered()
    for answer in answers {
      switch answer.outcome {
      case .success(let copies):
        gathered.copies += copies
        gathered.answered += 1
      case .failure(let reason):
        gathered.degraded.append(Degradation(channel: answer.channel, reason: reason))
      }
    }
    return gathered
  }

  private func readAll(_ copies: [ChannelCopy]) async -> (
    copies: [ChannelCopy], degraded: [Degradation]
  ) {
    var result: [ChannelCopy] = []
    var degraded: [Degradation] = []
    await withTaskGroup(of: (ChannelCopy, String?, ChannelCopy?).self) { group in
      for copy in copies {
        guard let channel = channels.first(where: { $0.id == copy.channel }) else { continue }
        let limit = timeout
        group.addTask {
          do {
            let full = try await ChannelTimeout.run(within: limit) {
              try await channel.readCopy(copy)
            }
            return (copy, nil, full)
          } catch {
            return (copy, "\(error)", nil)
          }
        }
      }
      for await (copy, failure, full) in group {
        if let full { result.append(full) } else { result.append(copy) }
        if let failure { degraded.append(Degradation(channel: copy.channel, reason: failure)) }
      }
    }
    return (result, degraded)
  }

  private func acknowledgeCopies(_ handled: LedgerSnapshot) async -> (
    acknowledged: [ChannelID], degraded: [Degradation]
  ) {
    let answers = await fanOut { channel in try await channel.acknowledge(handled: handled) }
    var acknowledged: [ChannelID] = []
    var degraded: [Degradation] = []
    for answer in answers {
      switch answer.outcome {
      case .success:
        acknowledged.append(answer.channel)
      case .failure(let reason):
        degraded.append(Degradation(channel: answer.channel, reason: reason))
        events.record(Event(kind: "ack_copy_failed", channel: answer.channel, detail: reason))
      }
    }
    return (acknowledged, degraded)
  }

  private struct Answer<Value: Sendable>: Sendable {
    enum Outcome: Sendable {
      case success(Value)
      case failure(String)
    }
    let channel: ChannelID
    let outcome: Outcome
  }

  /// Runs one call on every channel at once, each within its own timeout, in channel order.
  private func fanOut<Value: Sendable>(
    _ call: @escaping @Sendable (any Channel) async throws -> Value
  ) async -> [Answer<Value>] {
    let limit = timeout
    var answers: [(Int, Answer<Value>)] = []
    await withTaskGroup(of: (Int, Answer<Value>).self) { group in
      for (index, channel) in channels.enumerated() {
        group.addTask {
          do {
            let value = try await ChannelTimeout.run(within: limit) { try await call(channel) }
            return (index, Answer(channel: channel.id, outcome: .success(value)))
          } catch {
            return (index, Answer(channel: channel.id, outcome: .failure("\(error)")))
          }
        }
      }
      for await answer in group { answers.append(answer) }
    }
    return answers.sorted { $0.0 < $1.0 }.map(\.1)
  }

  // MARK: - Helpers

  private func parse(_ text: String) throws -> ItemKey {
    guard let key = ItemKey(parsing: text) else { throw ItemError.invalidKey(text) }
    return key
  }

  private func missing(_ key: ItemKey, _ gathered: Gathered) -> ItemError {
    gathered.answered == 0
      ? .unavailable("no channel answered, cannot look for \(key)") : .unknownKey(key.value)
  }

  private func record(_ degraded: [Degradation]) {
    for item in degraded {
      events.record(Event(kind: "degraded", channel: item.channel, detail: item.reason))
    }
  }
}
