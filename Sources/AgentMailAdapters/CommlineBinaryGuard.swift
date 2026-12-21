import AgentMailShared
import AgentMailApplication
import Foundation

/// Runs only a commline program that passes the trust checks: an absolute path, a regular file
/// that the caller or root owns, that group and others cannot write, and that can be executed.
/// A settings document names the program, so the name is checked on every run, not once.
public struct CommlineBinaryGuard: ProcessRunner {
  private let inner: any ProcessRunner
  private let callerID: UInt32

  public init(inner: any ProcessRunner, callerID: UInt32 = getuid()) {
    self.inner = inner
    self.callerID = callerID
  }

  public func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
    guard spec.executable.hasPrefix("/") else {
      throw FileTrust.Refusal(
        description: "commline.binary \(spec.executable) is not an absolute path")
    }
    try FileTrust.check(
      path: spec.executable, kind: .regularFile, label: "commline.binary", callerID: callerID,
      follow: true, rootMayOwn: true, mustExecute: true)
    return try await inner.run(spec, timeout: timeout)
  }
}
