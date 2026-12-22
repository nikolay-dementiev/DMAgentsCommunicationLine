import CommunicationLineInstall
import Foundation

/// Writes a file of the person.
public protocol PersonFiles: Sendable {
  func write(_ data: Data, to path: String, over expected: Data?, temporary: String) throws
}

extension PersonFileWriter: PersonFiles {}

/// Adds the mail section to the instruction files a plan names, after one question.
public struct SetupLink {
  public enum Outcome: Equatable, Sendable {
    case linked([String])
    case alreadyLinked
    /// The text to paste, one line each.
    case printed([String])
  }

  private let home: URL
  private let otherHome: Bool
  private let prompt: any ConsentPrompt
  private let writer: any PersonFiles
  private let target: LinkTarget
  private let clean: (String) -> String

  public init(
    home: URL, otherHome: Bool = false, prompt: any ConsentPrompt,
    writer: any PersonFiles = PersonFileWriter(), target: LinkTarget,
    clean: @escaping (String) -> String
  ) {
    self.home = home.standardizedFileURL
    self.otherHome = otherHome
    self.prompt = prompt
    self.writer = writer
    self.target = target
    self.clean = clean
  }

  public func run(_ data: Data, path: String, print: Bool) throws -> Outcome {
    throw ApplyRefused(code: "link_refused", reason: "not written yet")
  }
}
