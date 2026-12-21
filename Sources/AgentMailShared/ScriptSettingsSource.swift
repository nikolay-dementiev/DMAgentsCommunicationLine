import AgentMailApplication
import Foundation

/// Runs `<directory>/agents_settings_<agent>.sh` and returns what it prints.
public struct ScriptSettingsSource: SettingsScript {
  public struct Fault: Error, CustomStringConvertible {
    public let description: String
  }

  static let outputLimit = 256 * 1024

  private let directory: String
  private let runner: any ProcessRunner
  private let timeout: Duration
  private let callerID: UInt32

  public init(
    directory: String, runner: any ProcessRunner, timeout: Duration = .seconds(5),
    callerID: UInt32 = getuid()
  ) {
    self.callerID = callerID
    self.directory = directory
    self.runner = runner
    self.timeout = timeout
  }

  public func run(agent: String) async throws -> Data {
    guard !agent.isEmpty, !agent.hasPrefix("."), !agent.contains("/") else {
      throw Fault(description: "agent name \(agent) cannot name a settings script")
    }
    let path = "\(directory)/agents_settings_\(agent).sh"
    do {
      try FileTrust.check(
        path: directory, kind: .directory, label: "settings folder", callerID: callerID)
    } catch {
      throw Fault(description: "\(error)")
    }
    try checkScriptFile(path)
    let spec = ProcessSpec(
      executable: "/bin/bash", arguments: [path],
      environment: [
        "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LC_ALL": "C",
      ],
      outputLimit: Self.outputLimit)
    let result: ProcessResult
    do {
      result = try await runner.run(spec, timeout: timeout)
    } catch {
      throw Fault(description: "could not start \(path): \(error)")
    }
    if result.timedOut { throw Fault(description: "\(path) timed out") }
    if result.truncated {
      throw Fault(description: "\(path) printed more than 256 KiB or left its output open")
    }
    guard result.status == 0 else {
      let note = String(decoding: result.stderr.prefix(200), as: UTF8.self)
      throw Fault(description: "\(path) exited \(result.status): \(note)")
    }
    return result.stdout
  }

  /// A regular file, owned by the caller, that group and others cannot write: a planted script
  /// must not be executed.
  private func checkScriptFile(_ path: String) throws {
    let attributes: [FileAttributeKey: Any]
    do {
      attributes = try FileManager.default.attributesOfItem(atPath: path)
    } catch {
      throw Fault(description: "settings script \(path) is missing")
    }
    guard attributes[.type] as? FileAttributeType == .typeRegular else {
      throw Fault(description: "settings script \(path) is not a regular file")
    }
    guard (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == callerID else {
      throw Fault(description: "settings script \(path) is not owned by the caller")
    }
    let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
    guard mode & 0o022 == 0 else {
      throw Fault(description: "settings script \(path) is writable by group or others")
    }
  }
}
