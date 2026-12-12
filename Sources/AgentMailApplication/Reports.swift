import AgentMailDomain

public enum ItemError: Error, Equatable, CustomStringConvertible {
  case unknownKey(String)
  case invalidKey(String)
  /// Several senders used this Mail-Id; the names that tell their messages apart.
  case ambiguousKey(String, [String])
  case ledgerUnavailable(String)
  case unavailable(String)

  public var description: String {
    switch self {
    case .unknownKey(let key): return "no pending item \(key)"
    case .invalidKey(let key): return "not an item key: \(key)"
    case .ambiguousKey(let key, let names):
      return "\(key) was sent by several senders; name one of: \(names.joined(separator: ", "))"
    case .ledgerUnavailable(let reason): return "ledger unavailable: \(reason)"
    case .unavailable(let reason): return reason
    }
  }
}

/// What `inbox` shows: unhandled items, merged across channels, oldest first.
public struct InboxReport: Sendable, Equatable {
  public let items: [MergedItem]
  public let degraded: [Degradation]
  /// `true` when no channel answered, so an empty list says nothing.
  public let unreachable: Bool

  public init(items: [MergedItem], degraded: [Degradation], unreachable: Bool) {
    self.items = items
    self.degraded = degraded
    self.unreachable = unreachable
  }

  public var exitStatus: ExitStatus {
    if unreachable { return .failed }
    return degraded.isEmpty ? .ok : .degraded
  }
}

public struct ReadReport: Sendable, Equatable {
  public let item: MergedItem
  public let degraded: [Degradation]

  public init(item: MergedItem, degraded: [Degradation]) {
    self.item = item
    self.degraded = degraded
  }

  public var exitStatus: ExitStatus { degraded.isEmpty ? .ok : .degraded }
}

public struct AckReport: Sendable, Equatable {
  public let key: ItemKey
  /// What a person types to name the handled message.
  public let shownKey: String
  /// The ledger already held this key before the call.
  public let alreadyHandled: Bool
  /// Channels whose copy is acknowledged.
  public let acknowledged: [ChannelID]
  /// Channels whose copy could not be acknowledged now; reconcile retries them.
  public let degraded: [Degradation]

  public init(
    key: ItemKey, alreadyHandled: Bool, acknowledged: [ChannelID], degraded: [Degradation],
    shownKey: String? = nil
  ) {
    self.shownKey = shownKey ?? key.value
    self.key = key
    self.alreadyHandled = alreadyHandled
    self.acknowledged = acknowledged
    self.degraded = degraded
  }

  public var exitStatus: ExitStatus { degraded.isEmpty ? .ok : .partial }
}
