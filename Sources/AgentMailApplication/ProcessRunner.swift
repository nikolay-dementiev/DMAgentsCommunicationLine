import Foundation

public struct ProcessSpec: Sendable, Equatable {
  public let executable: String
  public let arguments: [String]
  /// The complete environment of the child; nothing is inherited.
  public let environment: [String: String]
  /// Standard output and standard error are each kept up to this many bytes.
  public let outputLimit: Int

  public init(
    executable: String, arguments: [String] = [], environment: [String: String] = [:],
    outputLimit: Int = 1_048_576
  ) {
    self.executable = executable
    self.arguments = arguments
    self.environment = environment
    self.outputLimit = outputLimit
  }
}

public struct ProcessResult: Sendable, Equatable {
  public let status: Int32
  public let stdout: Data
  public let stderr: Data
  /// The child was stopped because the deadline passed.
  public let timedOut: Bool
  /// More output was produced than `outputLimit`; the excess was dropped.
  public let truncated: Bool

  public init(status: Int32, stdout: Data, stderr: Data, timedOut: Bool, truncated: Bool) {
    self.status = status
    self.stdout = stdout
    self.stderr = stderr
    self.timedOut = timedOut
    self.truncated = truncated
  }
}

/// Runs a child process with a deadline. Throws only when the child cannot be started.
public protocol ProcessRunner: Sendable {
  func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult
}
