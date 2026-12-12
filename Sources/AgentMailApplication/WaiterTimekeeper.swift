/// Where the waiter reads monotonic time and how it sleeps between steps. The system one is the
/// default; a test drives a manual one, so that no limit of the loop depends on how fast the
/// machine or the test process is.
public protocol WaiterTimekeeper: Sendable {
  /// Time since an arbitrary fixed point; only differences are meaningful.
  func now() -> Duration
  func sleep(for duration: Duration) async throws
}

public struct SystemWaiterTimekeeper: WaiterTimekeeper {
  private let origin = ContinuousClock.now

  public init() {}

  public func now() -> Duration { ContinuousClock.now - origin }

  public func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
}
