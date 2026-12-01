import Foundation

/// The job launchd holds under a label: the plist it was loaded from and the program it runs.
public struct LoadedJob: Equatable, Sendable {
  public let plistPath: String
  public let programPath: String

  public init(plistPath: String, programPath: String) {
    self.plistPath = plistPath
    self.programPath = programPath
  }
}

/// What the install needs from launchd. The real one runs `launchctl`; tests record the calls.
public protocol LaunchdControl {
  /// The job loaded under `label`, or nil when none is.
  /// - Throws: when launchd gives no readable answer, so that a job is never taken for none.
  func loadedJob(label: String, userID: UInt32) throws -> LoadedJob?
  func bootstrap(plist: URL, userID: UInt32) throws
  func bootout(label: String, userID: UInt32) throws
}

/// Waits until the service answers on its socket.
public protocol ServiceReadiness {
  /// - Throws: when nothing answers within `seconds`.
  func waitUntilAnswering(socket: URL, within seconds: TimeInterval) throws
}
