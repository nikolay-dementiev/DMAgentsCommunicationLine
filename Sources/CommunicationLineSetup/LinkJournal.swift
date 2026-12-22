import CommunicationLineInstall
import Foundation

/// What `setup link` wrote of one plan. The line that says a file is about to be written holds
/// everything that taking it back needs, and is on disk before the write.
public final class LinkJournal {
  public struct Intent: Equatable, Sendable {
    public let path: String
    public let agent: String
    /// The bytes added at the end of the file.
    public let added: Data
    /// The hash of the file as it was read, or `absent`.
    public let before: String
    /// The hash of the file with the bytes added.
    public let after: String
    /// The name beside the file that the write used.
    public let temporary: String
  }

  public struct State: Equatable, Sendable {
    public var intents: [String: Intent] = [:]
    public var done: Set<String> = []

    public init() {}
  }

  public static func read(planSHA256: String, home: URL) throws -> State { State() }
}
