import CommunicationLineDomain
import Foundation

/// How many rows one cleanup run deleted.
public struct CleanupResult: Equatable, Sendable {
  public let deliveries: Int
  public let messages: Int
  public let activity: Int

  public init(deliveries: Int, messages: Int, activity: Int) {
    self.deliveries = deliveries
    self.messages = messages
    self.activity = activity
  }
}

/// The deletions retention needs. Pending mail is never among them.
public protocol RetentionStore {
  /// Deletes the deliveries of every message whose deliveries are all acknowledged, the newest
  /// of them before `cutoff`. A message with a pending delivery keeps all of its deliveries.
  func deleteAcknowledgedDeliveries(before cutoff: Date) throws -> Int
  /// Deletes messages that have no delivery left.
  func deleteMessagesWithoutDeliveries() throws -> Int
  /// Deletes activity records older than `cutoff`.
  func deleteActivity(before cutoff: Date) throws -> Int
  /// Deletes the oldest activity records until at most `rows` remain, whatever their age.
  func deleteActivity(beyondRows rows: Int) throws -> Int
  /// Deletes the ended starts reserved before `cutoff` that no letter names and none of whose
  /// noted letters is pending, and then the roots that nothing can reach any more.
  func deleteFinishedStarts(reservedBefore cutoff: Date) throws
}

/// What the most recent cleanup run did, for the health report.
public struct CleanupReport: Equatable, Sendable {
  public let at: Date
  /// The deletions, or the reason the run failed.
  public let outcome: Result<CleanupResult, CleanupFailure>
  /// False when the run committed its deletions but its own activity record could not be written.
  public let isRecorded: Bool

  public init(at: Date, outcome: Result<CleanupResult, CleanupFailure>, isRecorded: Bool = true) {
    self.at = at
    self.outcome = outcome
    self.isRecorded = isRecorded
  }
}

public struct CleanupFailure: Error, Equatable, Sendable {
  public let description: String

  public init(description: String) { self.description = description }
}

public enum CleanupError: Error, Equatable {
  case invalidSetting(String)
}

/// Deletes mail and activity that are past their retention, in one transaction.
public struct CleanupService {
  private let store: any RetentionStore
  private let settings: SettingsService
  private let transactions: any TransactionRunner
  private let clock: any WallClock
  private let startClock: any WallClock

  /// A start is kept a day longer than the longest window that counts it.
  private static let startAge = StartQuota.weekWindow + 86_400

  /// `startClock` is the clock the windows of starts are counted by; by default `clock`.
  public init(
    store: any RetentionStore, settings: SettingsService, transactions: any TransactionRunner,
    clock: any WallClock, startClock: (any WallClock)? = nil
  ) {
    self.store = store
    self.settings = settings
    self.transactions = transactions
    self.clock = clock
    self.startClock = startClock ?? clock
  }

  public func run() throws -> CleanupResult {
    let now = clock.now()
    let messageCutoff = try cutoff(now: now, key: "retention.messages.live")
    let activityCutoff = try cutoff(now: now, key: "retention.activity.live")
    guard case .integer(let rowCap) = try settings.serviceValue(of: "retention.activity.max_rows"),
      let maximumRows = Int(exactly: rowCap), maximumRows >= 1
    else { throw CleanupError.invalidSetting("retention.activity.max_rows") }
    return try transactions.atomically {
      let deliveries = try store.deleteAcknowledgedDeliveries(before: messageCutoff)
      let messages = try store.deleteMessagesWithoutDeliveries()
      try store.deleteFinishedStarts(reservedBefore: startClock.now() - Self.startAge)
      let activity =
        try store.deleteActivity(before: activityCutoff)
        + store.deleteActivity(beyondRows: maximumRows)
      return CleanupResult(deliveries: deliveries, messages: messages, activity: activity)
    }
  }

  private func cutoff(now: Date, key: String) throws -> Date {
    guard case .integer(let days) = try settings.serviceValue(of: key), days >= 1 else {
      throw CleanupError.invalidSetting(key)
    }
    return now.addingTimeInterval(-Double(days) * 86_400)
  }
}
