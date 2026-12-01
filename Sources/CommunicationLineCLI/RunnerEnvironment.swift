import Foundation

/// What the runner needs from the machine around it besides the service: time passing and the file
/// system. Tests replace both.
public struct RunnerEnvironment: Sendable {
  public let pause: @Sendable (TimeInterval) -> Void
  public let directoryExists: @Sendable (String) -> Bool
  public let now: @Sendable () -> Date
  /// Creates the file a new token goes into, before the token is asked for.
  public let reserveTokenFile: @Sendable (String) throws -> any ReservedTokenFile

  public init(
    pause: @escaping @Sendable (TimeInterval) -> Void,
    directoryExists: @escaping @Sendable (String) -> Bool,
    now: @escaping @Sendable () -> Date = { Date() },
    reserveTokenFile: @escaping @Sendable (String) throws -> any ReservedTokenFile = {
      try RunnerEnvironment.privateTokenFile($0)
    }
  ) {
    self.pause = pause
    self.directoryExists = directoryExists
    self.now = now
    self.reserveTokenFile = reserveTokenFile
  }

  /// A new file at `path` that only the caller can read.
  public static func privateTokenFile(_ path: String) throws -> any ReservedTokenFile {
    try TokenReservation(path: path)
  }

  public static let system = RunnerEnvironment(
    pause: { Thread.sleep(forTimeInterval: $0) },
    directoryExists: { path in
      var isDirectory: ObjCBool = false
      return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        && isDirectory.boolValue
    })
}
