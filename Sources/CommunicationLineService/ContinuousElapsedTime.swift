import CommunicationLineDomain
import Foundation

/// The continuous clock of the system, which also runs while the machine sleeps.
struct ContinuousElapsedTime: ElapsedTimeSource {
  private let origin = ContinuousClock.now

  func elapsed() -> TimeInterval {
    let parts = origin.duration(to: .now).components
    return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
  }
}
