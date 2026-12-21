import AgentMailCommlineChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import Foundation

/// The four tools of the switch kit.
public enum KitTool: String, CaseIterable, Sendable {
  case settings = "mail-settings"
  case flip = "mail-flip"
  case status = "mail-status"
  case retire = "mail-retire"
}

/// Exit statuses of the kit. Status 3 here means "refused, nothing was changed"; it is not the
/// facade's status 3 ("delivered, but not on every route channel").
public enum KitExit: Int32, Sendable {
  case done = 0
  case failed = 1
  case usage = 2
  case refused = 3
  case findings = 4
}

public struct KitResult: Equatable, Sendable {
  public let stdout: String
  public let stderr: String
  public let status: Int32

  public init(stdout: String, stderr: String, status: Int32) {
    self.stdout = stdout
    self.stderr = stderr
    self.status = status
  }
}

/// What the tools use from the machine, so that a test can replace each of them.
public struct KitDependencies: Sendable {
  public var clock: any WallClock
  public var writer: any MasterWriter
  public var terminal: any Terminal
  public var runner: any ProcessRunner
  /// Replaces the `principal list` call; `nil` means the real one over `runner`.
  public var directory: (any CommlineDirectory)?
  /// Replaces `MasterFile.viewDocument(for:)`; `nil` means the real one.
  public var viewDocument: (@Sendable (MasterFile, String) throws -> Data)?

  public init(
    clock: any WallClock, writer: any MasterWriter, terminal: any Terminal,
    runner: any ProcessRunner, directory: (any CommlineDirectory)? = nil,
    viewDocument: (@Sendable (MasterFile, String) throws -> Data)? = nil
  ) {
    self.clock = clock
    self.writer = writer
    self.terminal = terminal
    self.runner = runner
    self.directory = directory
    self.viewDocument = viewDocument
  }

  public static var live: KitDependencies {
    KitDependencies(
      clock: SystemWallClock(), writer: AtomicMasterWriter(), terminal: PosixTerminal(),
      runner: CommlineBinaryGuard(inner: FoundationProcessRunner()))
  }

  func makeViewDocument(_ master: MasterFile, _ name: String) throws -> Data {
    try (viewDocument ?? { try $0.viewDocument(for: $1) })(master, name)
  }

  func commlineDirectory(timeout: Duration) -> any CommlineDirectory {
    directory ?? ProcessCommlineDirectory(runner: runner, timeout: timeout)
  }
}

public enum KitMain {
  /// The entry point of the four executables: runs the command line and returns the exit status.
  public static func run(tool: KitTool, arguments: [String]) async -> Int32 {
    let result = await execute(
      tool: tool, arguments: arguments, environment: ProcessInfo.processInfo.environment)
    FileHandle.standardOutput.write(Data(result.stdout.utf8))
    FileHandle.standardError.write(Data(result.stderr.utf8))
    return result.status
  }

  public static func execute(
    tool: KitTool, arguments: [String], environment: [String: String],
    dependencies: KitDependencies = .live
  ) async -> KitResult {
    if arguments == ["--help"] {
      return KitResult(stdout: "usage: \(tool.rawValue) [options]\n", stderr: "", status: 0)
    }
    if arguments == ["--version"] {
      return KitResult(stdout: AgentMailVersion.current + "\n", stderr: "", status: 0)
    }
    let wantsJSON = arguments.contains("--json")
    do {
      switch tool {
      case .settings:
        return try await SettingsTool.run(
          arguments, environment: environment, dependencies: dependencies)
      case .flip:
        return try await FlipTool.run(
          arguments, environment: environment, dependencies: dependencies)
      case .status:
        return try await StatusTool.run(
          arguments, environment: environment, dependencies: dependencies)
      case .retire:
        return try await RetireTool.run(
          arguments, environment: environment, dependencies: dependencies)
      }
    } catch let usage as KitUsage {
      return KitRender.usage(tool, usage.message, json: wantsJSON)
    } catch let failure as KitFailure {
      return KitRender.failure(code: failure.code, message: failure.message, json: wantsJSON)
    } catch {
      return KitRender.failure(code: "internal", message: "\(error)", json: wantsJSON)
    }
  }
}
