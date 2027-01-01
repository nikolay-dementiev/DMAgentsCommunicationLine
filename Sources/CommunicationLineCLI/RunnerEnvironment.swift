import CommunicationLineApplication
import CommunicationLineSystem
import Darwin
import Foundation

/// What the runner needs from the machine around it besides the service: time passing and the file
/// system. Tests replace both.
public struct RunnerEnvironment: Sendable {
  public let pause: @Sendable (TimeInterval) -> Void
  public let directoryExists: @Sendable (String) -> Bool
  public let fileExists: @Sendable (String) -> Bool
  public let now: @Sendable () -> Date
  /// Creates the file a new token goes into, before the token is asked for.
  public let reserveTokenFile: @Sendable (String) throws -> any ReservedTokenFile
  /// Whether the reader of standard output is gone, as a closed pipe shows.
  public let outputClosed: @Sendable () -> Bool
  /// A name for one run of `events --follow`, made of letters, digits, hyphens and underscores.
  public let runIdentifier: @Sendable () -> String
  /// The signals that ask a follower to stop.
  public let stopSignals: any StopSignals
  /// How long a stopped follower tries to give its place back before it ends anyway.
  public let stopLimit: TimeInterval
  /// The zone a person reads times in.
  public let timeZone: TimeZone
  /// Tells when the process of a client session started.
  public let processes: any ProcessInspecting
  /// The address of the client session that runs this command, when the client gave one.
  public let inboxAddress: String?

  public init(
    pause: @escaping @Sendable (TimeInterval) -> Void,
    directoryExists: @escaping @Sendable (String) -> Bool,
    fileExists: @escaping @Sendable (String) -> Bool = {
      FileManager.default.fileExists(atPath: $0)
    },
    now: @escaping @Sendable () -> Date = { Date() },
    reserveTokenFile: @escaping @Sendable (String) throws -> any ReservedTokenFile = {
      try RunnerEnvironment.privateTokenFile($0)
    },
    outputClosed: @escaping @Sendable () -> Bool = { RunnerEnvironment.standardOutputClosed() },
    runIdentifier: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
    stopSignals: any StopSignals = NoStopSignals(), stopLimit: TimeInterval = 2,
    timeZone: TimeZone = .current,
    processes: any ProcessInspecting = SystemProcessInspector(), inboxAddress: String? = nil
  ) {
    self.pause = pause
    self.directoryExists = directoryExists
    self.fileExists = fileExists
    self.now = now
    self.reserveTokenFile = reserveTokenFile
    self.outputClosed = outputClosed
    self.runIdentifier = runIdentifier
    self.stopSignals = stopSignals
    self.stopLimit = stopLimit
    self.timeZone = timeZone
    self.processes = processes
    self.inboxAddress = inboxAddress
  }

  /// A pipe whose reader has gone reports a hang-up or an error on its write end; a terminal or a
  /// file reports neither. Only a test names another descriptor than standard output.
  public static func standardOutputClosed(_ descriptor: Int32 = STDOUT_FILENO) -> Bool {
    var watched = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
    guard poll(&watched, 1, 0) > 0 else { return false }
    return watched.revents & Int16(POLLHUP | POLLERR) != 0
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
    }, stopSignals: ProcessStopSignals(),
    inboxAddress: ProcessInfo.processInfo.environment["CLAUDE_CODE_MESSAGING_SOCKET"])
}
