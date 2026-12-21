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

  public func isTracked(_ path: String) -> Bool {
    var folder = URL(fileURLWithPath: path).deletingLastPathComponent()
    while files.kind(of: folder.appendingPathComponent(".git").path) == .absent {
      if folder.path == "/" { return false }
      folder.deleteLastPathComponent()
    }
    // Without the developer tools `git` is a shim that opens an install window.
    guard runner.status(of: "/usr/bin/xcode-select", ["-p"]) == 0 else { return true }
    let top = folder.path
    // A repository can name a program for git to run; this one is named off.
    let status = runner.status(
      of: "/usr/bin/git",
      [
        "-C", top, "-c", "core.fsmonitor=false", "--no-optional-locks", "--literal-pathspecs",
        "ls-files", "--error-unmatch", "--",
        String(path.dropFirst(top == "/" ? 1 : top.count + 1)),
      ])
    return status != 1
  }
}

public struct QuietPrograms: StatusRunner {
  public init() {}

  public func status(of program: String, _ arguments: [String]) -> Int32? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    // No variable of the caller reaches git, so none points it at another repository.
    process.environment = ["PATH": "/usr/bin:/bin"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      return nil
    }
    process.waitUntilExit()
    return process.terminationReason == .exit ? process.terminationStatus : nil
  }
}
