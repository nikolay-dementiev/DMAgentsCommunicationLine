import AgentMailDomain

extension ChannelSet {
  public func inbox() async throws -> InboxReport {
    _ = await reconcile()
    return await peek()
  }

  /// What is waiting, without changing it: nothing is acknowledged and no cursor moves. A handled
  /// item whose copy still waits is left out all the same.
  public func peek() async -> InboxReport {
    let gathered = await gatherPending()
    let snapshot = ledger.snapshot()
    let items = ItemMerger.naming(
      ItemMerger.merge(gathered.copies).filter { !snapshot.contains($0.key) })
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
    let typed = try parse(text)
    let gathered = await gatherPending()
    let key = try resolve(typed, in: gathered)
    let copies = gathered.copies.filter { $0.key == key }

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
    let named = MergedItem(
      key: item.key, copies: item.copies, conflict: item.conflict,
      shownKey: shownKey(of: key, in: gathered))
    return ReadReport(item: named, degraded: degraded)
  }

  public func acknowledge(_ text: String) async throws -> AckReport {
    let typed = try parse(text)
    let gathered = await gatherPending()
    let key = try resolve(typed, in: gathered)
    let alreadyHandled = ledger.snapshot().contains(key)
    do {
      try ledger.markHandled(key)
    } catch {
      throw ItemError.ledgerUnavailable("\(error)")
    }
    // The key is added by hand so that an unreadable ledger cannot stop its own copies being acked.
    let handled = ledger.snapshot().adding(key)
    let outcome = await acknowledgeCopies(handled)
    return AckReport(
      key: key, alreadyHandled: alreadyHandled, acknowledged: outcome.acknowledged,
      degraded: outcome.degraded, shownKey: shownKey(of: key, in: gathered))
  }

  /// Acknowledges every copy whose key is already in the ledger. Failures are retried by the
  /// next call, so they are events and not errors.
  @discardableResult
  public func reconcile() async -> [Degradation] {
    let snapshot = ledger.snapshot()
    guard !snapshot.isEmpty else { return [] }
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
        let timer = timer
        group.addTask {
          do {
            let full = try await ChannelTimeout.run(within: limit, sleep: timer) {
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
    let timer = timer
    var answers: [(Int, Answer<Value>)] = []
    await withTaskGroup(of: (Int, Answer<Value>).self) { group in
      for (index, channel) in channels.enumerated() {
        group.addTask {
          do {
            let value = try await ChannelTimeout.run(within: limit, sleep: timer) {
              try await call(channel)
            }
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

  /// The key of the one message that `typed` names among the pending copies. A message that is
  /// not handled yet wins over one that is; several of them need the sender to be told apart.
  private func resolve(_ typed: ItemKey, in gathered: Gathered) throws -> ItemKey {
    let named = gathered.copies.map(\.key).filter {
      $0.value == typed.value && (typed.sender == nil || $0.sender == typed.sender)
    }
    let snapshot = ledger.snapshot()
    let unhandled = named.filter { !snapshot.contains($0) }
    let pool = unhandled.isEmpty ? named : unhandled
    var distinct: [ItemKey] = []
    for key in pool where !distinct.contains(key) { distinct.append(key) }
    guard let first = distinct.first else { throw missing(typed, gathered) }
    guard distinct.count == 1 else {
      throw ItemError.ambiguousKey(typed.value, distinct.map(\.qualified).sorted())
    }
    return first
  }

  /// With the sender when several senders used this Mail-Id, so that the key can be typed back.
  private func shownKey(of key: ItemKey, in gathered: Gathered) -> String {
    let shared = gathered.copies.contains { $0.key.value == key.value && $0.key != key }
    return shared ? key.qualified : key.value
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
