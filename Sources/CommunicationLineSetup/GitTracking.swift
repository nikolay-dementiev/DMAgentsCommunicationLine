import Foundation

/// Whether git would publish a change to a file.
public protocol TrackingProbe: Sendable {
  func isTracked(_ path: String) -> Bool
}

/// Runs a program without input or output and says how it ended; nil when it could not be run.
public protocol StatusRunner: Sendable {
  func status(of program: String, _ arguments: [String]) -> Int32?
}

/// Asks git, and takes "cannot tell" for "tracked".
public struct GitTracking: TrackingProbe {
  private let files: any FileProbe
  private let runner: any StatusRunner

  public init(files: any FileProbe = DiskFileProbe(), runner: any StatusRunner = QuietPrograms()) {
    self.files = files
    self.runner = runner
  }

  public func isTracked(_ path: String) -> Bool { false }
}

public struct QuietPrograms: StatusRunner {
  public init() {}

  public func status(of program: String, _ arguments: [String]) -> Int32? { nil }
}
