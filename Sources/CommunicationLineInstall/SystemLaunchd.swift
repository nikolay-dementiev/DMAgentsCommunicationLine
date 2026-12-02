import Foundation

public struct CommandResult: Equatable, Sendable {
  public let status: Int32
  public let output: String

  public init(status: Int32, output: String) {
    self.status = status
    self.output = output
  }
}

/// Runs a program and waits for it. The real one starts a process; tests script the answers.
public protocol CommandRunning {
  func run(_ executable: String, _ arguments: [String]) throws -> CommandResult
}

public struct ProcessRunner: CommandRunning {
  public init() {}

  public func run(_ executable: String, _ arguments: [String]) throws -> CommandResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    // Read to the end before waiting, or a chatty child could fill the pipe and never exit.
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return CommandResult(
      status: process.terminationStatus,
      output: String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
  }
}

/// launchd of the logged-in user, driven through `launchctl`.
public struct SystemLaunchd: LaunchdControl {
  private static let launchctl = "/bin/launchctl"
  private let runner: any CommandRunning

  public init(runner: any CommandRunning = ProcessRunner()) {
    self.runner = runner
  }

  /// `launchctl print` exits 113 when the domain exists but holds no such service. Any other
  /// failure, for example 112 for a user without a graphical session, says nothing about the
  /// service, so it is an error and not an answer.
  private static let serviceNotFound: Int32 = 113

  public func loadedJob(label: String, userID: UInt32) throws -> LoadedJob? {
    let target = "gui/\(userID)/\(label)"
    let result = try run(["print", target])
    if result.status == Self.serviceNotFound { return nil }
    guard result.status == 0 else {
      throw InstallError.launchdAnswerUnreadable(
        target: target, reason: "print failed (\(result.status)): \(result.output)")
    }
    return LoadedJob(
      plistPath: try line("path", of: result.output, target: target),
      programPath: try line("program", of: result.output, target: target))
  }

  /// The job's own lines are indented by one tab; a nested block repeats some keys deeper. The
  /// format of `print` is not a promise of macOS, so anything but exactly one line is an error.
  private func line(_ key: String, of output: String, target: String) throws -> String {
    let prefix = "\t\(key) = "
    let values = output.split(separator: "\n").filter { $0.hasPrefix(prefix) }
      .map { String($0.dropFirst(prefix.count)) }
    guard values.count == 1, let value = values.first, !value.isEmpty else {
      throw InstallError.launchd(
        "the \(key) line of `launchctl print \(target)` could not be read, so it is not known "
          + "whose service is loaded; if it may be stopped, run `launchctl bootout \(target)` "
          + "and run the command again; a service stopped this way stays stopped until it is "
          + "loaded again")
    }
    return value
  }

  public func bootstrap(plist: URL, userID: UInt32) throws {
    try require(try run(["bootstrap", "gui/\(userID)", plist.path]), "bootstrap")
  }

  public func bootout(label: String, userID: UInt32) throws {
    try require(try run(["bootout", "gui/\(userID)/\(label)"]), "bootout")
  }

  /// A `launchctl` that cannot be started is a launchd failure, not a file error.
  private func run(_ arguments: [String]) throws -> CommandResult {
    do {
      return try runner.run(Self.launchctl, arguments)
    } catch {
      throw InstallError.launchdNotRun("\(error)")
    }
  }

  private func require(_ result: CommandResult, _ action: String) throws {
    guard result.status == 0 else {
      throw InstallError.launchd("\(action) failed (\(result.status)): \(result.output)")
    }
  }
}
