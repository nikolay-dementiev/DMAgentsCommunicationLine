import CommunicationLineDomain
import Foundation

/// One request of a run that follows the event stream. It is given back with
/// ``FollowLeasing/finish(_:)``.
public struct FollowRequest: Sendable {
  public let principal: PrincipalID
  public let run: String
  /// Whether this request started the run: the first one takes a place, later ones reuse it.
  public let isNewRun: Bool
  let serial: UInt64

  init(principal: PrincipalID, run: String, isNewRun: Bool, serial: UInt64) {
    self.principal = principal
    self.run = run
    self.isNewRun = isNewRun
    self.serial = serial
  }
}

/// What the event follower needs from the registry of followers: take a place for a run or be
/// refused, say that a request ended, and end a run.
public protocol FollowLeasing: Sendable {
  /// Starts a request of the run `run` of `principal`. The first request of a run takes a place,
  /// which counts against both limits; a limit of zero admits nobody. A run has one request in
  /// flight: a newer request cancels the older one through its `cancellation`.
  func begin(
    principal: PrincipalID, run: String, cancellation: WaitCancellation, perPrincipalLimit: Int,
    globalLimit: Int
  ) throws -> FollowRequest

  /// The request is over, however it ended. The place stays for ``FollowRegistry/leaseSeconds``
  /// seconds, so that the next request of the run finds it.
  func finish(_ request: FollowRequest)

  /// The request that started a run was refused: the run gives its place back, unless a newer
  /// request of the run has replaced this one.
  func abandon(_ request: FollowRequest)

  /// The run is over for good. A run that is not known is not an error.
  func end(principal: PrincipalID, run: String)
}

/// Counts the runs that follow the event stream, overall and per principal, so that a few callers
/// cannot hold every thread of the service. A place is a lease: it lasts while a request of the run
/// is in flight, a parked one included, and for ``leaseSeconds`` after the end of the last one.
/// Expired leases are dropped when the registry is next used. The state lives in memory only.
public final class FollowRegistry: FollowLeasing, ListeningRegistry, @unchecked Sendable {
  /// How long a place outlives the last request of its run.
  public static let leaseSeconds: TimeInterval = 60

  private struct Run: Hashable {
    let principal: PrincipalID
    let name: String
  }

  private struct Lease {
    let startedAt: Date
    /// The request in flight: its serial and the token that ends it. Nil between two requests.
    var inFlight: (serial: UInt64, cancellation: WaitCancellation)?
    /// When the last request ended. Meaningful only while nothing is in flight.
    var idleSince: Date
  }

  private let clock: any WallClock
  private let lock = NSLock()
  private var leases: [Run: Lease] = [:]
  private var nextSerial: UInt64 = 0

  public init(clock: any WallClock) {
    self.clock = clock
  }

  public func begin(
    principal: PrincipalID, run: String, cancellation: WaitCancellation, perPrincipalLimit: Int,
    globalLimit: Int
  ) throws -> FollowRequest {
    let key = Run(principal: principal, name: run)
    // The older request is told to end after the lock is left: cancelling runs code of its own.
    var replaced: WaitCancellation?
    let request: FollowRequest = try lock.withLock {
      let now = clock.now()
      dropExpired(at: now)
      nextSerial += 1
      if var lease = leases[key] {
        replaced = lease.inFlight?.cancellation
        lease.inFlight = (nextSerial, cancellation)
        leases[key] = lease
        return FollowRequest(principal: principal, run: run, isNewRun: false, serial: nextSerial)
      }
      let own = leases.keys.filter { $0.principal == principal }.count
      guard leases.count < globalLimit, own < perPrincipalLimit else {
        throw EventsError.tooManyFollowers
      }
      leases[key] = Lease(
        startedAt: now, inFlight: (nextSerial, cancellation), idleSince: now)
      return FollowRequest(principal: principal, run: run, isNewRun: true, serial: nextSerial)
    }
    replaced?.cancel()
    return request
  }

  public func finish(_ request: FollowRequest) {
    lock.withLock {
      let key = Run(principal: request.principal, name: request.run)
      guard var lease = leases[key], lease.inFlight?.serial == request.serial else { return }
      lease.inFlight = nil
      lease.idleSince = clock.now()
      leases[key] = lease
    }
  }

  public func abandon(_ request: FollowRequest) {
    lock.withLock {
      let key = Run(principal: request.principal, name: request.run)
      guard leases[key]?.inFlight?.serial == request.serial else { return }
      leases[key] = nil
    }
  }

  public func end(principal: PrincipalID, run: String) {
    let cancelled: WaitCancellation? = lock.withLock {
      leases.removeValue(forKey: Run(principal: principal, name: run))?.inFlight?.cancellation
    }
    cancelled?.cancel()
  }

  public func listeningSince(_ principal: PrincipalID) -> Date? {
    lock.withLock {
      dropExpired(at: clock.now())
      return leases.filter { $0.key.principal == principal }.values.map(\.startedAt).min()
    }
  }

  public func listeningPrincipals() -> Set<PrincipalID> {
    lock.withLock {
      dropExpired(at: clock.now())
      return Set(leases.keys.map(\.principal))
    }
  }

  /// A lease whose last request ended a lease time ago. The distance counts in either direction, so
  /// a clock set back does not hold a place for the time it was set back. Called with the lock held.
  private func dropExpired(at now: Date) {
    leases = leases.filter { _, lease in
      lease.inFlight != nil || abs(now.timeIntervalSince(lease.idleSince)) < Self.leaseSeconds
    }
  }
}
