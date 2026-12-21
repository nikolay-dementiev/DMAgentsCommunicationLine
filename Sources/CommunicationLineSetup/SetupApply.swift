import Foundation

/// The person at the keyboard. An agent that runs apply from a script has no terminal.
public protocol ConsentPrompt {
  var isInteractive: Bool { get }
  func ask(_ question: String) -> String?
}

/// The programs that do the steps.
public protocol ApplyRunner {
  func installMail() throws
  /// Runs `mail-settings apply` on the terminal of the person and returns its exit status.
  func mailSettings(planFile: String, sha256: String, settingsFolder: String) throws -> Int32
}

/// Nothing was changed.
public struct ApplyRefused: Error, Equatable {
  public let code: String
  public let reason: String
}

/// Something was done, and the journal says what.
public struct ApplyIncomplete: Error, Equatable {
  public let reason: String
}

public struct SetupApply {
  public enum Outcome: Equatable, Sendable {
    case applied, alreadyApplied
  }

  public init(
    home: URL, prompt: any ConsentPrompt, runner: any ApplyRunner,
    clean: @escaping (String) -> String,
    discover: @escaping ([String]) -> DiscoveryReport,
    existing: @escaping (DiscoveryReport) throws -> ExistingAccess
  ) {}

  public func run(_ data: Data, path: String) throws -> Outcome { .applied }
}
