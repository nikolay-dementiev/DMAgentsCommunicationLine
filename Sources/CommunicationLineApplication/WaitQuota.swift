import CommunicationLineDomain
import Foundation

/// Who has a `wait` parked in the service right now. The state lives in memory only: it is not
/// stored and does not survive a restart, and a waiter that reconnects is listening again.
public protocol ListeningRegistry: Sendable {
  /// When the oldest parked wait of `principal` started, or nil when it has none parked.
  func listeningSince(_ principal: PrincipalID) -> Date?
  /// Every principal with at least one wait parked.
  func listeningPrincipals() -> Set<PrincipalID>
  /// When the parked watch of `principal` started, or nil when it has none.
  func watchedSince(_ principal: PrincipalID) -> Date?
}

/// What a parked wait is for.
public enum WaitKind: Sendable {
  /// The agent listens: the end of the wait brings it the mail.
  case listen
  /// Something else looks for the agent, so it is not listening.
  case watch
}

/// A place taken by one parked wait; it is given back when that wait ends.
public struct WaitPlace: Sendable {
  public let number: UInt64

  public init(number: UInt64) { self.number = number }
}

/// What a message service needs from the registry of parked waits: take a place or be refused, and
/// give the place back.
public protocol WaitLimiting: Sendable {
  /// Takes a place for `principal`, or throws when either limit is already reached. The global
  /// limit counts both kinds, `perPrincipalLimit` only the places of this `kind`. A limit of zero
  /// admits nobody.
  func acquire(
    principal: PrincipalID, kind: WaitKind, at instant: Date, global: Int, perPrincipalLimit: Int
  ) throws -> WaitPlace
  func release(principal: PrincipalID, place: WaitPlace)
}

/// Counts the waits that are parked, overall and per principal, so that a few callers cannot hold
/// every thread of the service. It also knows since when each principal is listening or watched.
public final class WaitQuota: WaitLimiting, ListeningRegistry, @unchecked Sendable {
  private typealias Places = [PrincipalID: [UInt64: Date]]

  private let lock = NSLock()
  private var listening: Places = [:]
  private var watching: Places = [:]
  private var nextNumber: UInt64 = 0
  private var total = 0

  public init() {}

  /// The waits parked right now, watches included.
  public var activeCount: Int {
    lock.withLock { total }
  }

  public func listeningSince(_ principal: PrincipalID) -> Date? {
    lock.withLock { listening[principal]?.values.min() }
  }

  public func listeningPrincipals() -> Set<PrincipalID> {
    lock.withLock { Set(listening.keys) }
  }

  public func watchedSince(_ principal: PrincipalID) -> Date? {
    lock.withLock { watching[principal]?.values.min() }
  }

  public func acquire(
    principal: PrincipalID, kind: WaitKind, at instant: Date, global: Int, perPrincipalLimit: Int
  ) throws -> WaitPlace {
    try lock.withLock {
      let book = kind == .watch ? \WaitQuota.watching : \WaitQuota.listening
      guard total < global, self[keyPath: book][principal, default: [:]].count < perPrincipalLimit
      else { throw MessagingError.tooManyWaiters }
      total += 1
      nextNumber += 1
      self[keyPath: book][principal, default: [:]][nextNumber] = instant
      return WaitPlace(number: nextNumber)
    }
  }

  public func release(principal: PrincipalID, place: WaitPlace) {
    lock.withLock {
      for book in [\WaitQuota.listening, \WaitQuota.watching] {
        guard self[keyPath: book][principal]?.removeValue(forKey: place.number) != nil else {
          continue
        }
        total -= 1
        if self[keyPath: book][principal]?.isEmpty == true { self[keyPath: book][principal] = nil }
      }
    }
  }
}
