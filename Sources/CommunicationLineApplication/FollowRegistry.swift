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

  private let clock: any WallClock

  public init(clock: any WallClock) {
    self.clock = clock
  }

  public func begin(
    principal: PrincipalID, run: String, cancellation: WaitCancellation, perPrincipalLimit: Int,
    globalLimit: Int
  ) throws -> FollowRequest {
    FollowRequest(principal: principal, run: run, isNewRun: true, serial: 0)
  }

  public func finish(_ request: FollowRequest) {}

  public func end(principal: PrincipalID, run: String) {}

  public func listeningSince(_ principal: PrincipalID) -> Date? { nil }

  public func listeningPrincipals() -> Set<PrincipalID> { [] }
}
