import Foundation

/// What git would do with a change to a file.
public enum TrackingState: Equatable, Sendable {
  /// Outside a work tree, or ignored there.
  case free
  /// Git tracks it, or cannot say.
  case tracked
  /// The next `git add` would take it. `line`, added to the file at `exclude`, stops that.
  case notIgnored(line: String, exclude: String)
}

public protocol TrackingProbe: Sendable {
  func state(of path: String) -> TrackingState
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

  public func state(of path: String) -> TrackingState {
    var folder = URL(fileURLWithPath: path).deletingLastPathComponent()
    while files.kind(of: folder.appendingPathComponent(".git").path) == .absent {
      if folder.path == "/" { return .free }
      folder.deleteLastPathComponent()
    }
    // Without the developer tools `git` is a shim that opens an install window.
    guard runner.status(of: "/usr/bin/xcode-select", ["-p"]) == 0 else { return .tracked }
    let top = folder.path
    let relative = String(path.dropFirst(top == "/" ? 1 : top.count + 1))
    // A repository can name a program for git to run; this one is named off.
    let ask = { (words: [String]) in
      runner.status(
        of: "/usr/bin/git",
        ["-C", top, "-c", "core.fsmonitor=false", "--no-optional-locks"] + words + ["--", relative])
    }
    guard ask(["--literal-pathspecs", "ls-files", "--error-unmatch"]) == 1 else { return .tracked }
    // `check-ignore` refuses `--literal-pathspecs`; a name it reads as magic ends in an error.
    switch ask(["check-ignore", "-q", "--no-index"]) {
    case 0: return .free
    case 1:
      return .notIgnored(
        line: "/" + Self.pattern(relative), exclude: Self.excludeFile(of: folder, files: files))
    default: return .tracked
    }
  }

  /// The name as a line of an ignore file that matches it alone.
  private static func pattern(_ relative: String) -> String {
    var line = ""
    for character in relative {
      if "*?[\\".contains(character) { line.append("\\") }
      line.append(character)
    }
    return line.hasSuffix(" ") ? String(line.dropLast()) + "\\ " : line
  }

  private static func excludeFile(of top: URL, files: any FileProbe) -> String {
    let git = top.appendingPathComponent(".git")
    // In a linked work tree `.git` is a file and the list lives with the main repository.
    return files.kind(of: git.path) == .folder
      ? git.appendingPathComponent("info/exclude").path : "info/exclude of that repository"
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
