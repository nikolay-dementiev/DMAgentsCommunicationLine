import Foundation

/// Why an agent cannot be woken, with what to do about it.
public struct WakeRefusal: Error, Equatable {
  public let why: String
  public let wayOut: String

  public init(why: String, wayOut: String) {
    self.why = why
    self.wayOut = wayOut
  }
}

/// What switching waking on or off needs from the machine.
public protocol WakeHost {
  var storeFolder: String { get }
  var isInteractive: Bool { get }
  /// Nil when the person gave no answer.
  func ask(_ question: String) -> String?
  /// The folders the agent works in, once everything waking needs there is in place.
  func requireReady(
    agentID: String, name: String, identify: (String) throws -> String
  ) throws -> [String]
  func starterLoaded() throws -> Bool
  func loadStarter() throws
  func unloadStarter() throws
  /// Whether `mail-wake` runs, which is what tells the person that waking is held.
  var mailWakeEnabled: Bool { get }
}
